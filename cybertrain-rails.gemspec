# cybertrain-rails: runs part of a Rails application's requests in a
# cybertrain application kept under app/ctrain. cybertrain compiles an
# application into a native binary with its own HTTP server (no Rack, no
# FFI), so the gem does not load it into the Rails process: a route declared
# with `cybertrain` in config/routes.rb hands the request to a small reverse
# proxy, which forwards it to that binary over loopback HTTP.
require_relative "lib/cybertrain/rails/version"

Gem::Specification.new do |spec|
  spec.name = "cybertrain-rails"
  spec.version = Cybertrain::Rails::VERSION
  spec.authors = ["Saeki Mototsune"]
  spec.summary = "Route part of a Rails application to a cybertrain binary"
  spec.description = <<~TEXT
    Declare routes in config/routes.rb that Rails hands to a cybertrain
    application kept in app/ctrain. The gem adds the `cybertrain` routing
    DSL, a reverse proxy that forwards the matched requests to the compiled
    binary, rake tasks that build and run it (`bin/rails ctrain:build`),
    and, in development, starts `cybertrain server` on the first request
    that needs it.
  TEXT
  spec.license = "MIT"
  spec.homepage = "https://github.com/saeki-mototsune/cybertrain-rails"
  spec.metadata = {
    "source_code_uri" => "https://github.com/saeki-mototsune/cybertrain-rails",
    "rubygems_mfa_required" => "true"
  }
  spec.required_ruby_version = ">= 3.2"

  spec.files = Dir["lib/**/*", "README.md", "LICENSE"]
  spec.require_paths = ["lib"]

  spec.add_dependency "railties", ">= 7.1"
  spec.add_dependency "actionpack", ">= 7.1"
end
