# Runs the cybertrain server beside Puma, as Rails 8 runs Solid Queue:
#
#   # config/puma.rb
#   plugin :cybertrain if ENV["CYBERTRAIN_IN_PUMA"]
#
# Once Puma has booted, its main process starts `bin/rails ctrain:server`
# (the built binary outside development and test, on
# config.cybertrain.port), starts it again if it
# exits, and stops it when Puma stops or restarts. One server for the whole
# Puma, whatever the number of workers. In a container this replaces the
# separate `ctrain: bin/rails ctrain:server` process.
#
#   cybertrain_command ["bin/rails", "ctrain:server"]   # the default
require "puma/plugin"
require "cybertrain/rails/server_process"

module Puma
  class DSL
    # The command that runs the cybertrain server, as an Array.
    def cybertrain_command(command)
      @options[:cybertrain_command] = Array(command)
    end
  end
end

Puma::Plugin.create do
  def start(launcher)
    command = launcher.options[:cybertrain_command] || ["bin/rails", "ctrain:server"]
    log_writer = launcher.respond_to?(:log_writer) ? launcher.log_writer : launcher.events
    log = lambda do |message|
      log_writer.log(message)
    rescue Errno::EIO, Errno::EPIPE, Errno::EBADF
      nil
    end
    dir = launcher.options[:directory] || Dir.pwd
    @cybertrain = Cybertrain::Rails::ServerProcess.new(command, dir: dir, log: log)

    events = launcher.events
    booted, stopped, restart = if events.respond_to?(:after_booted)
                                 %i[after_booted after_stopped before_restart]
                               else
                                 %i[on_booted on_stopped on_restart]
                               end
    # Watches from Puma's boot on; it acts only between start and stop.
    in_background { @cybertrain.monitor }
    events.public_send(booted) { @cybertrain.start }
    events.public_send(stopped) { @cybertrain.stop }
    events.public_send(restart) { @cybertrain.stop }
  end
end
