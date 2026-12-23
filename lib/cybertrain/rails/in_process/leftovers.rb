module Cybertrain
  module Rails
    module InProcess
      # Rails files that define a class the cybertrain application defines
      # too: app/models/article.rb, still there after Article moved. Only
      # one Article fits in the process, and it is cybertrain's.
      #
      # A file is known by the constant Zeitwerk expects in it, compared
      # whole: app/controllers/admin/articles_controller.rb is a leftover
      # when cybertrain has an Admin::ArticlesController, and stays Rails'
      # when it only has an Admin.
      #
      # A directory inside such a class (app/models/article/slugger.rb,
      # Article::Slugger) may hold what has not moved. Zeitwerk would make
      # an Article module of it, in the way of cybertrain's class: it is
      # ignored as well, and given to an autoloader of its own once the
      # class is there.
      class Leftovers
        # config: the gem's; renamed: the constants that stay Rails'.
        def initialize(config, renamed)
          @config = config
          @renamed = renamed
          @files = {}
          @directories = {}
          @root = config.root_path.to_s
        end

        # Returns the files, sorted.
        def ignore!(autoloaders)
          @names = application_constants
          @main = autoloaders.main
          refuse_once_files(autoloaders.once)
          roots = roots_of(@main)
          roots.each { |dir, namespace| look_into(dir, namespace, roots, @main) }
          check_unloaded!
          @main.ignore(*@files.keys, *@directories.keys)
          @files.keys.sort
        end

        # Raises when Rails' side of the process has a class of the
        # cybertrain application already: an initializer that requires the
        # leftover, say. Constants are looked up without autoloading.
        def check_unloaded!
          @files.each { |file, name| raise_loaded(file, name) if loaded?(file) }
          @names.each do |name|
            file = source_of(name)
            raise_loaded(file, name) if file && rails_file?(file)
          end
        end

        # The file, from Rails' root, that was not loaded because the
        # application defines name; nil for any other name.
        def file_of(name)
          file = @files.key(name)
          file && shown(file)
        end

        # After the application is loaded.
        def attach_directories!
          @files.merge(@directories).each { |path, name| raise_missing(path, name) unless Object.const_defined?(name) }
          kept = @directories.reject { |dir, _| Dir.glob("#{dir}/**/*.rb").all? { |file| @files.key?(file) } }
          return if kept.empty?

          loader = Zeitwerk::Loader.new
          loader.tag = "cybertrain-rails.inside"
          loader.inflector = @main.inflector
          kept.each { |dir, name| loader.push_dir(dir, namespace: Object.const_get(name)) }
          loader.ignore(*@files.keys)
          loader.setup
        end

        private

        # The full names of the classes and modules the cybertrain
        # application defines, but for the ones that stay Rails' and for a
        # module that is only written around another definition (the Admin of
        # Admin::ArticlesController): Rails may have that one too.
        def application_constants
          defined = Cybertrain::Preview::Embedded.application_definitions(@root)
          names = defined.flat_map { |file, found| found.reject { |name| namespace_only?(name, file, found) } }
          names.reject { |name| name.split("::").intersect?(@renamed) }.to_set
        end

        # A class around another one is defined there, whatever the file's
        # name is (`class Order; class Line` in orders.rb): only a module may
        # be a mere namespace.
        def namespace_only?(name, file, found)
          last = name.split("::").last
          return false if found.none? { |other| other.start_with?("#{name}::") }
          return false if last.downcase == File.basename(file, ".rb").delete("_").downcase

          text = File.read(File.join(@root, file), encoding: "UTF-8").scrub
          !text.match?(/^[^#\n]*\bclass\s+(?:\w*::)*#{Regexp.escape(last)}\b(?!::)/)
        end

        # {directory => the name of its namespace, "" for the top level}:
        # the autoload paths, which Rails hands to the autoloader when it
        # sets it up, and what the application pushed itself.
        def roots_of(autoloader)
          paths = ::ActiveSupport::Dependencies.autoload_paths.map(&:to_s).select { |dir| File.directory?(dir) }
          own = autoloader.dirs(namespaces: true).transform_values { |mod| mod == Object ? "" : mod.name }
          paths.to_h { |dir| [dir, ""] }.merge(own)
        end

        # A file in config.autoload_once_paths cannot be ignored any more.
        def refuse_once_files(autoloader)
          roots = autoloader.dirs(namespaces: true).transform_values { |mod| mod == Object ? "" : mod.name }
          roots.each { |dir, namespace| look_into(dir, namespace, roots, autoloader) }
          file, name = @files.first
          @files = {}
          @directories = {}
          return if file.nil?

          raise Error, "#{shown(file)} defines #{name}, which the cybertrain application defines too, and is in " \
                       "config.autoload_once_paths: delete it, or #{keep(name)}"
        end

        # inside: whether dir is within a class of the application, whose
        # directory is ignored as a whole.
        def look_into(dir, namespace, roots, autoloader, inside: false)
          Dir.children(dir).sort.each do |child|
            path = File.join(dir, child)
            next if child.start_with?(".") || path == @root || roots.key?(path) || ignored?(autoloader, path)

            if File.directory?(path)
              if collapsed?(autoloader, path)
                look_into(path, namespace, roots, autoloader, inside: inside)
                next
              end
              name = constant(namespace, child, path, autoloader)
              own = @names.include?(name)
              @directories[path] = name if own && !inside
              look_into(path, name, roots, autoloader, inside: inside || own)
            elsif child.end_with?(".rb")
              name = constant(namespace, child.delete_suffix(".rb"), path, autoloader)
              @files[path] = name if @names.include?(name)
            end
          end
        end

        def constant(namespace, basename, path, autoloader)
          name = autoloader.inflector.camelize(basename, path)
          namespace.empty? ? name : "#{namespace}::#{name}"
        end

        # Zeitwerk answers these for its own classes, under these names.
        def ignored?(autoloader, path) = autoloader.respond_to?(:__ignores?) && autoloader.__ignores?(path)

        def collapsed?(autoloader, path) = autoloader.respond_to?(:__collapse?) && autoloader.__collapse?(path)

        def loaded?(file)
          $LOADED_FEATURES.include?(file) || $LOADED_FEATURES.include?(File.realpath(file))
        end

        # The file that defined the constant; nil when nothing has, or Ruby
        # does not know.
        def source_of(name)
          scope = Object
          *outer, last = name.split("::")
          outer.each do |part|
            return nil if scope.autoload?(part, false) || !scope.const_defined?(part, false)

            scope = scope.const_get(part, false)
            return nil unless scope.is_a?(Module)
          end
          return nil if scope.autoload?(last, false) || !scope.const_defined?(last, false)

          scope.const_source_location(last, false)&.first
        end

        # A file of the Rails application, not of its gems (vendor/bundle)
        # nor of the cybertrain application.
        def rails_file?(file)
          return false if [@root, *Gem.path].any? { |dir| file.start_with?("#{dir}/") }

          file.start_with?("#{@config.rails_root}/")
        end

        def raise_loaded(file, name)
          raise Error, "#{shown(file)} was loaded before the cybertrain application, which defines #{name} too: " \
                       "remove what loads it (a require in an initializer, for instance), or #{keep(name)}"
        end

        def raise_missing(path, name)
          raise Error, "#{shown(path)} is not loaded, since a file of the cybertrain application defines #{name}; but " \
                       "nothing in the cybertrain application loads that file: delete it, require it, or #{keep(name)}"
        end

        def shown(file) = file.delete_prefix("#{@config.rails_root}/")

        def keep(name)
          "name #{name.split("::").first} in config.cybertrain.spec_keep_rails to keep Rails' in specs"
        end
      end
    end
  end
end
