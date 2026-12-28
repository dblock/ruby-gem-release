# frozen_string_literal: true

require 'open3'

module RubyGemRelease
  module RSpec
    # Runs each Rake task in its own process. One `bundle exec rake` process is started for the project and forks for each task,
    # so Ruby, Bundler, and Rake are loaded once.
    class TaskRunner
      RAKEFILE = File.expand_path('serve_tasks.rb', __dir__)
      # The process reads these when it starts, so a change needs a new one.
      STARTUP_VARIABLES = /\A(?:(?:BUNDLE|RUBY|GEM_|LC_|LD_|DYLD_).*|GEMRC|HOME|LANG|PATH)\z/

      def initialize(directory:)
        @directory = directory
        @mutex = Mutex.new
        @output, @error, @server_error = %w[output error server-error].map { |name| File.join(directory, "task-#{name}.txt") }
      end

      # Returns the standard output, the standard error, and whether the task succeeded.
      def run(name, environment:, chdir:)
        chdir = File.expand_path(chdir)
        @mutex.synchronize do
          reused = run_forked(name, environment, chdir) if reusable?(environment) && started?(environment, chdir)
          reused || run_alone(name, environment, chdir)
        end
      end

      def close
        @server&.close
        @server = nil
      end

      private

      # Returns nil when the process died before it received the task.
      def run_forked(name, environment, chdir)
        [@output, @error].each { |path| File.write(path, '') }
        return unless sent?([name, chdir, changes(environment), @output, @error])

        success = answer
        [File.read(@output), "#{File.read(@error)}#{File.read(@server_error) unless @server}", success]
      end

      def run_alone(name, environment, chdir)
        output, error, status = Open3.capture3(environment, *command, name, chdir: chdir, unsetenv_others: true)
        [output, error, status.success?]
      end

      def command
        [Gem.ruby, '-S', 'bundle', 'exec', 'rake']
      end

      # Bundler can load files next to the Gemfile, such as a version file that a release changes, so a bundle inside the
      # project needs a new process for each task. So does `RUBYOPT`, which can load any file.
      def reusable?(environment)
        gemfile = environment['BUNDLE_GEMFILE']
        return false if environment['RUBYOPT']
        return false unless Process.respond_to?(:fork) && gemfile && File.absolute_path?(gemfile) && File.file?(gemfile)

        !File.realpath(gemfile).start_with?("#{File.realpath(@directory)}/")
      end

      # A process that cannot start leaves the task to `run_alone`, which reports why.
      def started?(environment, chdir)
        startup = startup(environment, chdir)
        return true if @server && @startup == startup

        close
        @startup = startup
        @environment = environment.transform_values(&:dup)
        @server = IO.popen(environment, [*command, '--rakefile', RAKEFILE], 'r+b', chdir: chdir, unsetenv_others: true, err: [@server_error, 'w'])
        answer
      end

      def startup(environment, chdir)
        gemfile = environment.fetch('BUNDLE_GEMFILE')
        lockfiles = ["#{gemfile}.lock", gemfile.sub(/\.rb\z/, '.locked'), environment['BUNDLE_LOCKFILE']].compact
        bundle = [gemfile, *lockfiles].map { |path| File.read(path) if File.file?(path) }
        [chdir, environment.select { |key, _| STARTUP_VARIABLES.match?(key) }.transform_values(&:dup), bundle]
      end

      def changes(environment)
        removed = (@environment.keys - environment.keys).to_h { |key| [key, nil] }
        environment.reject { |key, value| @environment[key] == value }.merge(removed)
      end

      def sent?(message)
        Marshal.dump(message, @server)
        @server.flush
        true
      rescue Errno::EPIPE
        close
        false
      end

      # Closes a process that did not answer, so its answer is never taken for the next task's.
      def answer
        answered = false
        result = Marshal.load(@server) # rubocop:disable Security/MarshalLoad -- serve_tasks.rb writes the answers.
        answered = true
        result
      rescue EOFError, TypeError
        false
      ensure
        close unless answered
      end
    end
  end
end
