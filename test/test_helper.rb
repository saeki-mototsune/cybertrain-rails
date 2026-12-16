$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "json"
require "logger"
require "socket"
require "stringio"
require "webrick"
require "zlib"
require "cybertrain/rails"

module CybertrainRailsTest
  # A stand-in for the cybertrain server: answers /echo with what it
  # received, and a few paths that exercise the proxy.
  class Upstream
    attr_reader :port, :hits

    def initialize
      @hits = Queue.new
      started = Queue.new
      @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: "127.0.0.1",
                                        Logger: WEBrick::Log.new(File::NULL), AccessLog: [],
                                        StartCallback: -> { started << true })
      @port = @server.config[:Port]
      @server.mount("/", Servlet, self)
      @thread = Thread.new { @server.start }
      # shutdown before start has run would leave start running forever.
      started.pop
    end

    # Every method reaches handle (WEBrick's proc handler takes GET, HEAD
    # and POST only).
    class Servlet < WEBrick::HTTPServlet::AbstractServlet
      def initialize(server, upstream)
        super(server)
        @upstream = upstream
      end

      def service(req, res)
        @upstream.handle(req, res)
      end
    end

    def shutdown
      @server.shutdown
      @thread.join
    end

    def handle(req, res)
      @hits << req.path
      case req.path
      when "/slow"
        sleep 1
        res.body = "late"
      when "/cookies"
        res.cookies << WEBrick::Cookie.new("a", "1")
        res.cookies << WEBrick::Cookie.new("b", "2")
        res.body = "ok"
      when "/gzip"
        io = StringIO.new
        gz = Zlib::GzipWriter.new(io)
        gz.write("compressed body")
        gz.close
        res["content-encoding"] = "gzip"
        res["content-type"] = "text/plain"
        res.body = io.string
      when "/stream"
        res["content-type"] = "text/event-stream"
        res.chunked = true
        reader, writer = IO.pipe
        res.body = reader
        Thread.new do
          3.times do |i|
            writer.write("data: #{i}\n\n")
            sleep 0.05
          end
          writer.close
        end
      when "/fixed"
        # The same bytes each time, with a Content-Length.
        res["content-type"] = "text/plain; charset=utf-8"
        res.body = "fixed body"
      when "/fixed-chunked"
        res["content-type"] = "text/plain; charset=utf-8"
        res.chunked = true
        res.body = "fixed body"
      when "/tagged"
        res["etag"] = '"v1"'
        res.body = "fixed body"
      when "/redirect"
        res.status = 303
        res["location"] = "/articles/1"
      else
        res["content-type"] = "application/json"
        res["x-upstream"] = "yes"
        headers = {}
        req.each { |name, value| headers[name] = value }
        res.body = JSON.generate(
          "method" => req.request_method, "path" => req.path, "query" => req.query_string,
          "body" => req.body.to_s, "headers" => headers
        )
      end
    end
  end

  def self.free_port
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    server.close
    port
  end

  def self.config_for(port)
    config = Cybertrain::Rails::Configuration.new
    config.port = port
    config.spawn = false
    config
  end

  def self.body_of(response)
    text = +""
    response[2].each { |chunk| text << chunk }
    response[2].close if response[2].respond_to?(:close)
    text
  end
end
