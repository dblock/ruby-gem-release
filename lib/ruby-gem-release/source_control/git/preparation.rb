# frozen_string_literal: true

require 'fileutils'

module RubyGemRelease
  module SourceControl
    class Git
      class Preparation
        # Directories ruby/setup-ruby's bundler-cache writes into the checkout.
        SETUP_DIRECTORIES = %w[vendor/bundle/ .bundle/].freeze
        # The lockfile Bundler writes next to a Gemfile when none is committed.
        SETUP_LOCKFILE = %r{(?:\A|/)(?:Gemfile\.lock|gems\.locked|[^/]+\.gemfile\.lock)\z}

        def initialize(directory:, &command)
          @path = File.join(directory, 'prepared-tree')
          @edits = File.join(directory, 'release-edits')
          @command = command
        end

        def check_clean!
          entries = changes
          # A dirty checkout holds work that the release did not make, so there is nothing safe to restore.
          FileUtils.rm_f(@edits)
          return if entries.empty?

          message = unexpected_changes('Release requires a clean checkout after dependency installation', entries)
          ignores = setup_ignores(entries)
          raise message if ignores.empty?

          raise "#{message}\n#{setup_hint(ignores)}"
        end

        def stage_changes!
          if block_given?
            verify!
            yield
          end
          paths = changed_paths
          run('--literal-pathspecs', 'add', '--', *paths) unless paths.empty?
          FileUtils.mkdir_p(File.dirname(@path))
          File.write(@path, run('write-tree').strip)
        end

        # Stages the edits of a release and remembers their paths, so that restore_release! can put them back.
        # The checkout is verified first, so everything that differs afterwards was changed by the release.
        def stage_release!
          forget_edits_unless_verified
          staged = false
          begin
            yield
            stage_changes!
            staged = true
          ensure
            attempt_restore unless staged
          end
          File.write(@edits, run('diff', '--cached', '--name-only', '-z', '--no-renames', 'HEAD'))
        end

        # Puts the release edits back as HEAD has them. New files and other changes are left and listed.
        # Does nothing once the release is committed.
        def restore_release!
          restore(File.read(@edits).split("\0")) if File.file?(@edits)
        end

        # Lines with the paths that differ from HEAD, staged or not, without those that Git ignores.
        def changed_files
          listed(folded(changes))
        end

        def verify!
          entries = changes
          return if entries.empty? && !File.file?(@path)

          prepared = File.file?(@path) && File.read(@path)
          staged_only = entries.all? { |entry| entry.first[1] == ' ' }
          return if staged_only && prepared == run('write-tree').strip

          raise unexpected_changes('Working tree or index changed outside release preparation; commit refused', entries)
        end

        def clear!
          FileUtils.rm_f([@path, @edits])
        end

        private

        # A checkout that changed since the last step holds work that the release did not make.
        def forget_edits_unless_verified
          verify!
        rescue StandardError
          FileUtils.rm_f(@edits)
          raise
        end

        # The error that stopped preparation is the one to report.
        def attempt_restore
          restore(changes.reject { |status, _| status == '??' }.flat_map { |_, path, source| [path, source].compact })
        rescue StandardError => e
          warn "Restoring the release files failed. #{e.message}"
        end

        def restore(paths)
          unless paths.empty?
            run('reset', '--quiet', 'HEAD', '--', *pathspecs(paths))
            committed = run('ls-tree', '-r', '-z', '--name-only', '--full-tree', 'HEAD', '--', *paths).split("\0")
            run('checkout', '--quiet', 'HEAD', '--', *pathspecs(committed)) unless committed.empty?
          end
          clear!
          report_restored(!paths.empty?)
        end

        def pathspecs(paths)
          paths.map { |path| ":(top,literal)#{path}" }
        end

        def report_restored(restored)
          left = folded(changes).map { |status, path| "  #{status} #{path.inspect}" }
          return if left.empty? && !restored

          warn 'Restored the release files.' if restored
          warn "These other changes were left in the checkout:\n#{left.join("\n")}" unless left.empty?
        end

        def changed_paths
          changes.flat_map do |status, path, source|
            next [] if status[1] == ' '

            status[0].match?(/[RC]/) ? [path] : [path, source].compact
          end.uniq
        end

        def changes
          fields = run('status', '--porcelain=v1', '-z', '--untracked-files=all').split("\0")
          entries = []
          until fields.empty?
            field = fields.shift
            entry = [field[0, 2], field[3..]]
            entry << fields.shift if entry.first.match?(/[RC]/)
            entries << entry
          end
          entries
        end

        # Ignore lines for untracked Ruby setup output, in a stable order.
        def setup_ignores(entries)
          untracked = entries.filter_map { |status, path| path if status == '??' }
          directories = SETUP_DIRECTORIES.select { |directory| untracked.any? { |path| setup_directory(path) == directory } }
          lockfiles = untracked.select { |path| setup_lockfile?(path) }
          (directories + lockfiles).map { |path| "/#{path}" }
        end

        def setup_lockfile?(path)
          !setup_directory(path) && SETUP_LOCKFILE.match?(path)
        end

        def setup_directory(path)
          SETUP_DIRECTORIES.find { |directory| path.start_with?(directory) }
        end

        def setup_hint(ignores)
          lockfile = ' (or commit the lockfile)' if ignores.any? { |line| SETUP_LOCKFILE.match?(line) }
          "Ruby setup wrote these into the checkout; add them to .gitignore#{lockfile}:\n#{ignores.map { |line| "  #{line}" }.join("\n")}"
        end

        # Folds untracked files under setup directories into one line per directory.
        def folded(entries)
          entries.each_with_object([]) do |entry, result|
            status, path = entry
            directory = setup_directory(path) if status == '??'
            next result << entry unless directory

            result << ['??', directory] unless result.include?(['??', directory])
          end
        end

        def listed(entries)
          details = entries.first(20).map { |status, path, source| "  #{status} #{path.inspect}#{" (from #{source.inspect})" if source}" }
          details << "  ... #{entries.size - 20} more paths" if entries.size > 20
          details
        end

        def unexpected_changes(message, entries)
          entries = folded(entries)
          "#{message} (#{entries.size} paths):\n#{listed(entries).join("\n")}\n" \
            'Remove generated files, restore unexpected tracked/index changes, or intentionally ignore dependency artifacts such as .bundle/config and vendor/bundle. ' \
            'Stage intended release edits with stage_changes! during preparation, not publication.'
        end

        def run(*)
          @command.call(*)
        end
      end
    end
  end
end
