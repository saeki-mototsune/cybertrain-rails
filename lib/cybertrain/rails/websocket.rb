require "net/protocol"
require "net/http"
require "socket"
require "active_support/fork_tracker"

module Cybertrain
  module Rails
    # WebSocket through a `cybertrain` route: the proxy makes the handshake
    # with the cybertrain server itself (Handshake), and once the server
    # has answered 101, takes the browser's connection from the Rack server
    # (full hijack) and hands both sockets to the process's Relay. Nothing
    # here reads a frame: after the 101 the two peers talk to each other,
    # pings, limits and the close handshake included.
    module WebSocket
      # Seconds an open connection may stand still when bytes wait for a
      # peer that does not take them, or when one side has ended and the
      # other has not. An idle connection has no limit: the cybertrain
      # server pings it.
      STALL_TIMEOUT = 30

      # Whether env asks for a WebSocket (RFC 6455 4.1): a GET without a
      # body, with `Upgrade: websocket` and `Connection: upgrade`. Any
      # other request with an Upgrade header is an ordinary one, forwarded
      # without that header.
      def self.request?(env)
        env["REQUEST_METHOD"] == "GET" &&
          env["HTTP_UPGRADE"].to_s.strip.casecmp?("websocket") &&
          env["HTTP_CONNECTION"].to_s.split(",").any? { |token| token.strip.casecmp?("upgrade") } &&
          env["CONTENT_LENGTH"].to_i.zero? && !env.key?("HTTP_TRANSFER_ENCODING")
      end

      # Closes a socket (or a TLS wrapper of one) that may be closed or
      # broken already.
      def self.close(io)
        io.close
      rescue IOError, SystemCallError
        nil
      end

      # The request to the cybertrain server and the head of its answer.
      # Net::HTTP cannot make it: it reads past a 101, waiting for the
      # response after it.
      class Handshake
        # The largest response head read before giving up on the server.
        MAX_HEAD = 64 * 1024

        attr_reader :socket, :status

        # Connects, sends the request and reads the answer's head. Raises
        # what the connection raised (SystemCallError, Net::OpenTimeout,
        # Net::ReadTimeout, EOFError...).
        def initialize(config, path, headers)
          @read_timeout = config.read_timeout
          @head = request_head(path, headers)
          @socket = connect(config)
          begin
            send_request
            read_head
          rescue StandardError
            close
            raise
          end
        end

        def switched?
          status == 101
        end

        # The 101 as the server sent it, and whatever came right behind it
        # (the server may send its first frames at once).
        def first_bytes
          @head + @rest
        end

        # An answer that is not a 101 (a 403, a redirect), as Net::HTTP
        # would have given it: yields the response, whose body is still to
        # be read.
        def response
          io = Net::BufferedIO.new(Replay.new(first_bytes, @socket), read_timeout: @read_timeout)
          response = Net::HTTPResponse.read_new(io)
          response.reading_body(io, true) { yield response }
        end

        def close
          WebSocket.close(@socket)
        end

        private

        def connect(config)
          socket = Socket.tcp(config.host, config.port, connect_timeout: config.open_timeout)
          socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
          socket
        end

        def request_head(path, headers)
          raise ArgumentError, "the request path has a space or a line break" if path.b.match?(/[\s\0]/n)

          head = "GET ".b << path.b << " HTTP/1.1\r\n"
          headers.each do |name, value|
            line = name.b << ": " << value.b
            raise ArgumentError, "the #{name} header has a line break" if line.match?(/[\r\n\0]/n)

            head << line << "\r\n"
          end
          head << "\r\n"
        end

        def send_request
          rest = @head
          until rest.empty?
            sent = @socket.write_nonblock(rest, exception: false)
            if sent == :wait_writable
              @socket.wait_writable(@read_timeout) or raise Net::WriteTimeout
            else
              rest = rest.byteslice(sent..)
            end
          end
        end

        # Reads up to the end of the head, past any 1xx but a 101. The
        # whole of it gets read_timeout, not each read.
        def read_head
          deadline = @read_timeout && (monotonic + @read_timeout)
          buffer = "".b
          loop do
            finish = buffer.index("\r\n\r\n")
            if finish
              @head = buffer.slice!(0, finish + 4)
              @status = status_of(@head)
              @rest = buffer
              return if switched? || @status >= 200
            else
              raise Net::HTTPBadResponse, "response head too large" if buffer.bytesize > MAX_HEAD

              buffer << read_some(deadline)
            end
          end
        end

        def status_of(head)
          line = head.match(%r{\AHTTP/1\.[01] (\d{3})\b})
          raise Net::HTTPBadResponse, "wrong status line: #{head.lines.first.to_s.chomp.inspect}" unless line

          line[1].to_i
        end

        def read_some(deadline)
          loop do
            data = @socket.read_nonblock(16 * 1024, exception: false)
            raise EOFError, "end of file reached" if data.nil?
            return data unless data == :wait_readable

            left = deadline && (deadline - monotonic)
            raise Net::ReadTimeout if left && left <= 0

            @socket.wait_readable(left)
          end
        end

        def monotonic
          Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end

        # The server's socket with the bytes already read put back in front,
        # for Net::BufferedIO.
        class Replay
          def initialize(bytes, socket)
            @bytes = bytes
            @socket = socket
          end

          def read_nonblock(size, *buffer, exception: true)
            return @socket.read_nonblock(size, *buffer, exception: exception) if @bytes.empty?

            data = @bytes.slice!(0, size)
            buffer.empty? ? data : buffer.first.replace(data)
          end

          def to_io
            @socket
          end

          def closed?
            @socket.closed?
          end
        end
      end

      # One process's relayed connections, all moved by one thread that
      # waits on their sockets, so an open WebSocket costs two sockets and
      # no thread. The thread starts with the first connection. It touches
      # only sockets, never Rails: it does not hold up Puma's stop, which
      # waits for requests alone, and the connections end with the process.
      class Relay
        def initialize(logger: nil)
          @logger = logger
          clear
          # A forked child (a Puma worker forked by another, fork in
          # application code) has copies of the sockets and not the thread:
          # with the copies open, the browser would not see the connection
          # end when this process ends it.
          @fork_hook = ActiveSupport::ForkTracker.after_fork { forget }
        end

        # The connections open or being made.
        def count
          @mutex.synchronize { @count }
        end

        # Counts one more connection, or answers false when limit are open.
        # Each reservation ends with release, or with the connection added.
        def reserve(limit)
          @mutex.synchronize do
            return false if @count >= limit.to_i

            @count += 1
            true
          end
        end

        def release
          @mutex.synchronize { @count -= 1 if @count.positive? }
        end

        # Takes over both sockets of a reserved connection. first_bytes go
        # to the client before anything else.
        def add(client, upstream, first_bytes)
          connection = Connection.new(client, upstream, first_bytes)
          @mutex.synchronize do
            @arrived << connection
            @thread = start unless @thread&.alive?
          end
          wake
        end

        # Closes every connection and ends the thread (tests, reset!).
        def stop
          ActiveSupport::ForkTracker.unregister(@fork_hook)
          thread = @mutex.synchronize do
            current = @thread
            @thread = nil
            current
          end
          thread&.kill
          thread&.join
          (@connections.keys + @arrived).each(&:close)
          [@wake_reader, @wake_writer].each(&:close)
        end

        private

        def clear
          @mutex = Mutex.new
          @count = 0
          @arrived = []
          @connections = {}.compare_by_identity
          # What the thread waits for, kept from one turn to the next (most
          # turns move a few connections of many): the flows by the socket
          # they wait to read or write, and the connections to look at
          # again without a socket's word, at once (busy) or each second.
          @readers = {}.compare_by_identity
          @writers = {}.compare_by_identity
          @busy = {}.compare_by_identity
          @timed = {}.compare_by_identity
          @wake_reader, @wake_writer = IO.pipe
          @read_list = @write_list = nil
          @thread = nil
        end

        def start
          thread = Thread.new { run }
          thread.name = "cybertrain websocket relay"
          thread.report_on_exception = true
          thread
        end

        def wake
          @wake_writer.write_nonblock(".", exception: false)
        end

        def run
          loop do
            turn
          rescue StandardError => e
            # Not one connection's failure (advance ends that one): start
            # over with none, rather than leave them open and unmoved.
            @logger&.error("[cybertrain] WebSocket relay: #{e.class}: #{e.message}")
            @connections.keys.each { |connection| finish(connection) }
          end
        end

        # Sleeps until something is to be done, and does it.
        def turn
          @read_list ||= [@wake_reader, *@readers.keys]
          @write_list ||= @writers.keys
          timeout = if @busy.any? then 0
                    elsif @timed.any? then 1
                    end
          readable, writable = IO.select(@read_list, @write_list, nil, timeout)
          due = @busy.merge(@timed)
          readable&.each { |io| mark(@readers[io], due) unless io.equal?(@wake_reader) }
          writable&.each { |io| mark(@writers[io], due) }
          take_arrivals(due) if readable&.first.equal?(@wake_reader)
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          due.each_key do |connection|
            if over?(connection, now)
              finish(connection)
            else
              watch(connection)
            end
          end
        end

        def mark(flow, due)
          flow.ready
          due[flow.connection] = true
        end

        def take_arrivals(due)
          @wake_reader.read_nonblock(1024, exception: false)
          arrived = @mutex.synchronize { @arrived.shift(@arrived.size) }
          arrived.each { |connection| @connections[connection] = due[connection] = true }
        end

        # Notes what a connection waits for now.
        def watch(connection)
          waits = connection.flows.map(&:waiting_for)
          connection.flows.each_with_index do |flow, i|
            @read_list = nil if note(@readers, flow.source, flow, waits[i] == :read)
            @write_list = nil if note(@writers, flow.sink, flow, waits[i] == :write)
          end
          note(@busy, connection, true, waits.include?(:turn))
          note(@timed, connection, true, connection.timed?)
        end

        # Puts key in or takes it out; true when that changed the table.
        def note(table, key, value, wanted)
          return false if table.key?(key) == wanted

          wanted ? table[key] = value : table.delete(key)
          true
        end

        def finish(connection)
          connection.flows.each do |flow|
            @readers.delete(flow.source)
            @writers.delete(flow.sink)
          end
          @read_list = @write_list = nil
          [@connections, @busy, @timed].each { |table| table.delete(connection) }
          connection.close
          release
        end

        # Moves a connection's bytes; true when it is over. One that fails
        # ends alone.
        def over?(connection, now)
          connection.advance(now)
        rescue IOError, SystemCallError
          true
        rescue StandardError => e
          # A TLS error, whose class is the Rack server's own.
          @logger&.warn("[cybertrain] WebSocket closed: #{e.class}: #{e.message}")
          true
        end

        # In a forked child: drops the copies. Only the file descriptors:
        # closing a TLS socket itself would send its peer a goodbye.
        def forget
          (@connections.keys + @arrived).each(&:forget)
          [@wake_reader, @wake_writer].each(&:close)
          clear
        end
      end

      # A browser's socket and the cybertrain server's, and the two flows of
      # bytes between them.
      class Connection
        attr_reader :flows

        def initialize(client, upstream, first_bytes)
          @client = client
          @upstream = upstream
          @flows = [Flow.new(self, upstream, client, first_bytes), Flow.new(self, client, upstream)]
          @moved_at = nil
          tune
        end

        # Moves what can be moved. True when the connection is over: both
        # ways ended, or nothing moved for STALL_TIMEOUT while it had to.
        def advance(now)
          was_timed = timed?
          moved = @flows.map(&:advance).any?
          return true if @flows.all?(&:ended?)

          @moved_at = now if moved || !was_timed || @moved_at.nil?
          now - @moved_at > STALL_TIMEOUT
        end

        # Whether standing still ends the connection: a peer does not take
        # what waits for it, or one way has ended.
        def timed?
          @flows.any? { |flow| flow.ended? || flow.blocked? }
        end

        def close
          WebSocket.close(@client)
          WebSocket.close(@upstream)
        end

        def forget
          WebSocket.close(@client.to_io)
          WebSocket.close(@upstream.to_io)
        end

        private

        # The kernel's keep-alive finds a browser that vanished without a
        # word; small frames are not held back. Best effort: the socket is
        # whatever the Rack server uses (a UNIX socket takes neither).
        def tune
          io = @client.to_io
          io.setsockopt(Socket::SOL_SOCKET, Socket::SO_KEEPALIVE, 1)
          io.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
        rescue StandardError
          nil
        end
      end

      # One direction of a connection. It holds at most the bytes of one
      # read, and reads no more until they are written: a slow reader slows
      # its peer down through TCP, as if the two were connected directly.
      class Flow
        CHUNK = 16 * 1024
        # Reads and writes one connection may make before the others get
        # their turn.
        TURNS = 8

        attr_reader :connection, :source, :sink

        def initialize(connection, source, sink, pending = "".b)
          @connection = connection
          @source = source
          @sink = sink
          @pending = pending
          @ready = true
          @ended = false
        end

        def ready
          @ready = true
        end

        def ended?
          @ended
        end

        def blocked?
          !@ended && !@pending.empty?
        end

        # What it waits for: :read or :write (its socket), :turn (nothing,
        # it stopped to let the others run), nil once ended.
        def waiting_for
          return nil if @ended
          return :turn if @ready

          @pending.empty? ? :read : :write
        end

        # Moves bytes until a socket would block; true when some moved. The
        # source is read until it says so, not until select is silent: a
        # TLS socket may hold decrypted bytes select knows nothing of. A
        # source that broke raises, and the connection ends.
        def advance
          return false if @ended || !@ready

          moved = false
          TURNS.times do
            done = @pending.empty? ? read : write
            moved ||= done
            unless done
              @ready = false
              break
            end
          end
          moved
        end

        private

        def read
          data = begin
            @source.read_nonblock(CHUNK, exception: false)
          rescue IO::WaitReadable, IO::WaitWritable
            # Puma's TLS socket raises these in some versions, whatever
            # `exception:` says.
            :wait_readable
          rescue EOFError
            nil
          end
          case data
          when :wait_readable, :wait_writable then false
          when nil
            finish
            false
          else
            @pending = data
            true
          end
        end

        def write
          # The write of an older Puma's TLS socket blocks: only when the
          # socket has room.
          return false unless @sink.is_a?(IO) || @sink.to_io.wait_writable(0)

          sent = @sink.write_nonblock(@pending.byteslice(0, CHUNK), exception: false)
          return false if sent.is_a?(Symbol)

          @pending = @pending.byteslice(sent..)
          true
        rescue IO::WaitReadable, IO::WaitWritable
          false
        rescue IOError, SystemCallError
          # This peer takes no more; what it sent before is still read by
          # the other flow, which then finds the end.
          @ended = true
          false
        end

        # The source sends no more: tell the sink so and leave the other
        # way open. Below TLS, whose sockets cannot end one way.
        def finish
          @ended = true
          @sink.to_io.close_write
        rescue IOError, SystemCallError
          nil
        end
      end
    end
  end
end
