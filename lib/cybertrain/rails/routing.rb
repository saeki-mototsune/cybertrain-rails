module Cybertrain
  module Rails
    # The `cybertrain` method of config/routes.rb.
    #
    #   Rails.application.routes.draw do
    #     # /reports and everything under it, every method
    #     cybertrain "/reports"
    #
    #     # only these routes; Rails matches them, cybertrain answers
    #     cybertrain do
    #       get  "/feed/:id"
    #       post "/ingest", as: :ingest
    #     end
    #
    #     # an API whose cybertrain routes are written without the prefix
    #     cybertrain "/api/v2", strip_prefix: true
    #
    #     # an ETag and 304s as a controller's response gets (Rack::ETag)
    #     cybertrain do
    #       get "/api/v1/rates", etag: true
    #     end
    #   end
    #
    # `etag: true` (on `cybertrain` itself, for all its routes, or on one
    # route of the block) reads a small body whole so Rack::ETag can digest
    # it; see Proxy. `etag: 50_000` sets the route's own limit in bytes.
    #
    # A format after the path reaches cybertrain too, as Rails' own
    # `resources` takes one: /reports.json with `cybertrain "/reports"` (not
    # with `strip_prefix: true`, which would leave a format of nothing, nor
    # where the path ends in a dynamic segment: "/:username" would take
    # /robots.txt).
    #
    # Each route is an ordinary Rails route whose endpoint is the proxy, so
    # it takes part in `bin/rails routes`, `scope`, `constraints` and the
    # path helpers (`reports_path`) like any other.
    module Routing
      # What the path of a format's route ends with: a route of its own, so
      # that the path's keeps its helper and takes no format.
      FORMAT = ".:ctrain_format".freeze
      private_constant :FORMAT

      def cybertrain(path = nil, via: :all, strip_prefix: false, as: nil, etag: false, **options, &block)
        prefix = strip_prefix ? Routing.join_paths(@scope[:path].to_s, path.to_s) : nil
        proxy = Cybertrain::Rails.proxy(strip_prefix: prefix, etag: etag)

        if block
          dsl = DSL.new(self, proxy)
          if path
            scope(path) { dsl.instance_exec(&block) }
          else
            dsl.instance_exec(&block)
          end
          return
        end

        raise ArgumentError, "cybertrain needs a path, or a block of routes" if path.nil?

        normalized = Routing.chomp_slashes(path.to_s)
        as = cybertrain_route_name(normalized) if as.nil?
        if normalized.empty?
          match "/", to: proxy, via: via, format: false, as: as, **options
          match "*ctrain_path", to: proxy, via: via, format: false, as: nil, **options
        else
          match normalized, to: proxy, via: via, format: false, as: as, **options
          if !strip_prefix && Routing.format_after?(normalized)
            match "#{normalized}#{FORMAT}", to: proxy, via: via, format: false, as: nil, **options
          end
          match "#{normalized}/*ctrain_path", to: proxy, via: via, format: false, as: nil, **options
        end
      end

      private

      # Rails names a route to a Rack endpoint only when told to: name the
      # prefix route after its path ("/admin/reports" -> admin_reports) as
      # Rails does for `get "admin/reports"`, unless the path has dynamic
      # segments or the name is taken.
      def cybertrain_route_name(path)
        segments = path.split("/").reject(&:empty?)
        return nil if segments.empty?

        candidate = segments.join("_").tr("-.", "__")
        return nil unless candidate.match?(/\A[a-z_][a-z0-9_]*\z/i)

        full = respond_to?(:name_for_action, true) ? name_for_action(candidate, nil) : candidate
        return nil if full.nil? || @set.named_routes.key?(full)

        candidate
      rescue ArgumentError, NoMethodError
        nil
      end

      public

      # path without its trailing slashes ("/a//" -> "/a", "///" -> "").
      # A loop, not /\/+\z/, which backtracks quadratically on many slashes.
      def self.chomp_slashes(path)
        text = path.dup
        text.chop! while text.end_with?("/")
        text
      end

      # Whether a format may follow path (without trailing slashes): only
      # after a last segment that is fixed text, with and without each part
      # in parentheses ("/:username(/posts)" may end in either).
      def self.format_after?(path)
        ends = endings(path).filter_map { |ending| chomp_slashes(ending).split("/").last }
        ends.any? && ends.none?(/[:*]/)
      end

      # path with and without what is optional in it.
      def self.endings(path)
        optional = path[/\([^()]*\)/]
        return [path] unless optional

        endings(path.sub(optional) { "" }) + endings(path.sub(optional) { optional[1..-2] })
      end

      # path without its leading and trailing slashes.
      def self.trim_slashes(path)
        text = chomp_slashes(path)
        text = text[1..] while text.start_with?("/")
        text
      end

      def self.join_paths(scope_path, path)
        "/#{[scope_path, path].join("/").split("/").reject(&:empty?).join("/")}"
      end

      # The block form: each verb draws a route to the proxy (with its own
      # `etag:` when given one).
      class DSL
        def initialize(mapper, proxy)
          @mapper = mapper
          @proxy = proxy
        end

        %i[get post put patch delete options].each do |verb|
          define_method(verb) do |path, etag: nil, **options|
            @mapper.match(path, to: proxy_for(etag), via: verb, format: false, **options)
          end
        end

        def match(path, via: :all, etag: nil, **options)
          @mapper.match(path, to: proxy_for(etag), via: via, format: false, **options)
        end

        # Everything under path (path itself included, a format after it too).
        def all(path, etag: nil, **options)
          proxy = proxy_for(etag)
          normalized = Routing.chomp_slashes(path.to_s)
          @mapper.match(normalized.empty? ? "/" : normalized, to: proxy, via: :all, format: false, **options)
          if Routing.format_after?(normalized)
            @mapper.match("#{normalized}#{FORMAT}", to: proxy, via: :all, format: false, **options, as: nil)
          end
          @mapper.match("#{normalized}/*ctrain_path", to: proxy, via: :all, format: false)
        end

        def scope(*args, &block)
          @mapper.scope(*args) { instance_exec(&block) }
        end

        def constraints(*args, &block)
          @mapper.constraints(*args) { instance_exec(&block) }
        end

        private

        def proxy_for(etag)
          etag.nil? ? @proxy : @proxy.with(etag: etag)
        end
      end
    end
  end
end
