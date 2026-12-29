# frozen_string_literal: true

require_relative '../trusted_publishers'
require_relative '../workflow/branch_updates_advice'

module RubyGemRelease
  class TrustedPublishers
    # What `rake release:trust:add` and `release:trust:list` do, with settings from the environment.
    class Setup
      KEY_FILE = '~/.config/rubygems/trusted_publishers_key'
      REUSABLE_WORKFLOW = 'dblock/ruby-gem-release'
      PENDING_URL = 'https://rubygems.org/profile/oidc/pending_trusted_publishers'
      REPOSITORY = %r{\A[\w.-]+/[\w.-]+\z}
      GITHUB_URL = %r{\A(?:(?:git\+)?(?:https?|ssh|git)://(?:[^@/]+@)?github\.com/|(?:[^@/]+@)?github\.com:)([\w.-]+)/([\w.-]+?)(?:\.git)?/?\z}

      # branch_updates: and branches: are those of the release workflow. Without branch_updates:, there is no advice about it.
      def initialize(environment: ENV, input: $stdin, output: $stdout, branch_updates: nil, branches: nil)
        @environment = environment
        @input = input
        @output = output
        @branch_updates = branch_updates
        @branches = branches
      end

      def list
        name = gem_name
        publishers = client.list(name)
        return @output.puts("#{name} has no trusted publisher.") if publishers.empty?

        publishers.each { |publisher| @output.puts "#{name} trusts #{publisher.description}." }
      rescue GemNotFound => e
        raise "#{e.message} For a new gem, run release:trust:add DRY_RUN=true to see the pending trusted publisher values."
      end

      def add
        name = gem_name
        publisher = publisher_settings
        return plan(name, publisher) if dry_run?

        added, created = client.add(name, publisher)
        @output.puts "#{name} #{created ? 'now trusts' : 'already trusts'} #{added.description}."
        advise(publisher.repository)
      rescue GemNotFound => e
        raise "#{e.message} #{pending_hint(publisher)}"
      end

      private

      # Publishing is trusted by now, so nothing here fails the task.
      def advise(repository)
        return if @branch_updates.nil?

        Workflow::BranchUpdatesAdvice.new(updates: @branch_updates, branches: @branches, api: GitHubAPI.new(repository: repository)).messages.each { |message| @output.puts message }
      rescue StandardError => e
        @output.puts "Could not read whether the rules of #{repository} let a release update its branch, so check them yourself. #{Workflow::BranchUpdatesAdvice::TAG_ONLY}. #{e.message}"
      end

      def plan(name, publisher)
        @output.puts "Would trust #{publisher.description} to publish #{name}, unless the gem already does."
        @output.puts "A new gem has no API for this. #{pending_hint(publisher)}"
      end

      # RubyGems offers pending trusted publishers only on its website.
      def pending_hint(publisher)
        values = publisher.attributes.map { |field, value| "#{field}=#{value}" }.join(', ')
        "For a new gem, create a pending trusted publisher at #{PENDING_URL} with #{values}. It expires after 12 hours unless the gem is published."
      end

      def publisher_settings
        repository = checked(setting('REPOSITORY') || inferred_repository, REPOSITORY, 'REPOSITORY must be a GitHub repository as owner/name.')
        workflow = checked(setting('WORKFLOW') || 'release.yml', /\A[\w.-]+\.ya?ml\z/, 'WORKFLOW must be a workflow filename such as release.yml.')
        environment = checked(setting('ENVIRONMENT') || 'release', /\A[\w.-]+\z/, 'ENVIRONMENT must be a GitHub environment name.')
        check_environment!(Publisher.new(repository: repository, workflow: workflow, environment: environment, workflow_repository: workflow_repository(repository, workflow)))
      end

      # The reusable workflow's repository, when the calling workflow is not the publisher itself.
      # RubyGems matches the file that publishes, which for a reusable workflow is the called one.
      def workflow_repository(repository, workflow)
        value = @environment.key?('WORKFLOW_REPOSITORY') ? @environment['WORKFLOW_REPOSITORY'] : detected_workflow_repository(workflow)
        return if value.to_s.empty? || value == repository

        checked(value, REPOSITORY, 'WORKFLOW_REPOSITORY must be a GitHub repository as owner/name, or empty.')
      end

      # Without any local workflow, assumes the setup in the README, which calls this project's reusable workflow.
      def detected_workflow_repository(workflow)
        return unless workflow == 'release.yml'

        files = Dir['.github/workflows/*.{yml,yaml}']
        return REUSABLE_WORKFLOW if files.empty? || files.any? { |path| calls_reusable_workflow?(path) }
        return if files.include?(".github/workflows/#{workflow}")

        raise ArgumentError, "No workflow calls the reusable workflow of #{REUSABLE_WORKFLOW}, and there is no release.yml. Set WORKFLOW to the file that publishes."
      end

      def calls_reusable_workflow?(path)
        File.read(path).match?(%r{^\s*uses:\s*['"]?#{REUSABLE_WORKFLOW}/\.github/workflows/release\.yml@})
      end

      def check_environment!(publisher)
        return publisher unless publisher.workflow_repository == REUSABLE_WORKFLOW && publisher.environment != 'release'

        raise ArgumentError, "ENVIRONMENT must be release, which the reusable workflow of #{REUSABLE_WORKFLOW} runs in."
      end

      def gem_name
        checked(setting('GEM_NAME') || gemspec&.name, /\A[\w.-]+\z/, 'Set GEM_NAME to a gem name, or run in a directory with one gemspec.')
      end

      def inferred_repository
        urls = [gemspec&.metadata&.fetch('source_code_uri', nil), gemspec&.homepage, origin_url]
        match = urls.compact.filter_map { |url| GITHUB_URL.match(url) }.first
        match && "#{match[1]}/#{match[2]}"
      end

      def origin_url
        url = IO.popen(%w[git remote get-url origin], err: File::NULL, &:read).strip
        url unless url.empty?
      end

      def gemspec
        paths = Dir['*.gemspec']
        @gemspec ||= Gem::Specification.load(File.expand_path(paths.first)) if paths.one?
      end

      def client
        TrustedPublishers.new(key: api_key, otp: method(:one_time_code))
      end

      # TOKEN_FILE wins over RUBYGEMS_API_KEY, which wins over the default file.
      def api_key
        file = setting('TOKEN_FILE')
        key = (setting('RUBYGEMS_API_KEY') unless file) || key_from(file || KEY_FILE)
        return key if key && !key.empty?

        raise "Set RUBYGEMS_API_KEY, or save an API key with the configure_trusted_publishers scope in #{file || KEY_FILE}."
      end

      def key_from(file)
        path = File.expand_path(file)
        File.read(path).strip if File.file?(path)
      end

      def one_time_code
        code = setting('GEM_HOST_OTP_CODE')
        return code if code
        raise 'RubyGems asks for a one-time code. Set GEM_HOST_OTP_CODE.' unless @input.tty?

        @output.print 'RubyGems one-time code: '
        @input.gets.to_s.strip
      end

      def dry_run?
        value = setting('DRY_RUN')
        return false if value.nil? || value == 'false'
        return true if value == 'true'

        raise ArgumentError, 'DRY_RUN must be true or false.'
      end

      def setting(name)
        value = @environment[name]
        value unless value.to_s.empty?
      end

      def checked(value, pattern, message)
        return value if value && pattern.match?(value)

        raise ArgumentError, message
      end
    end
  end
end
