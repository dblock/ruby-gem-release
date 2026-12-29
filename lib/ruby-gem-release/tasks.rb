# frozen_string_literal: true

require 'rake'
require_relative 'release'
require_relative 'release_failure'
require_relative 'execution_provider'
require_relative 'version/ruby_constant'
require_relative 'workflow/environment'
require_relative 'workflow/failure'
require_relative 'workflow/ruby_gems_credentials'
require_relative 'workflow/preflight'
require_relative 'workflow/recovery_artifact'
require_relative 'workflow/attestation'
require_relative 'publisher/ruby_gems'
require_relative 'trusted_publishers/setup'

module RubyGemRelease
  class Tasks
    include Rake::DSL

    def self.install(workflow: nil, package: nil, publisher: Publisher::RubyGems.new, provider: ExecutionProvider.current)
      instance = new(workflow: workflow, package: package, publisher: publisher, provider: provider)
      yield instance if block_given?
      instance.install
    end

    def initialize(workflow: nil, package: nil, publisher: Publisher::RubyGems.new, provider: ExecutionProvider.current)
      @workflow = workflow
      @package = package
      @publisher = publisher
      @provider = provider
    end

    def install
      namespace :release do
        install_validate_task
        install_callback_tasks
        install_publish_task
        install_result_tasks
        install_workflow_tasks
        install_trust_tasks
      end
    end

    def validate(&block)
      raise ArgumentError, 'validate requires a block' unless block
      raise ArgumentError, 'validate already configured' if @validate

      @validate = block
    end

    def prepare(&block)
      raise ArgumentError, 'prepare requires a block' unless block
      raise ArgumentError, 'prepare already configured' if @prepare

      @prepare = block
    end

    def bump(&block)
      raise ArgumentError, 'bump requires a block' unless block
      raise ArgumentError, 'bump already configured' if @bump

      @bump = block
    end

    def publish(&block)
      raise ArgumentError, 'publish requires a block' unless block
      raise ArgumentError, 'publish already configured' if @publish

      @publish = block
    end

    def success(&block)
      raise ArgumentError, 'success requires a block' unless block
      raise ArgumentError, 'success already configured' if @success

      @success = block
    end

    def failure(&block)
      raise ArgumentError, 'failure requires a block' unless block
      raise ArgumentError, 'failure already configured' if @failure

      @failure = block
    end

    private

    def install_trust_tasks
      namespace :trust do
        desc "Trust this repository's release workflow to publish the gem"
        task(:add) { TrustedPublishers::Setup.new(**branch_settings).add }
        desc "List the gem's trusted publishers"
        task(:list) { TrustedPublishers::Setup.new.list }
      end
    end

    # Only the standard workflows have a setting to give advice about.
    def branch_settings
      return {} unless @workflow.respond_to?(:branch_updates)

      { branch_updates: @workflow.branch_updates, branches: @workflow.branches }
    end

    def install_validate_task
      desc 'Validate release preconditions'
      task :validate do
        with_failure_capture('release:validate') { validate_release }
      end
    end

    def validate_release
      raise ArgumentError, 'Release validation failed: callback returned false' if @validate && @validate.call(context('release:validate', preparing: true)) == false

      puts 'Release validation passed.'
    end

    def install_workflow_tasks
      namespace :workflow do
        install_workflow_context_tasks
        task(:failure_phase) { Workflow::Failure.phase!(provider: @provider) }
        install_preflight_task
        task(:credentials) do
          with_failure_capture('release:workflow:credentials') do
            Workflow::RubyGemsCredentials.new(owner: @provider.fetch('RUBYGEMS_OWNER_ID', ''), provider: @provider).configure!
          end
        end
      end
    end

    def install_preflight_task
      task(:preflight) do
        with_failure_capture('release:workflow:preflight') do
          branch = @workflow.release_branch if @workflow.respond_to?(:release_branch)
          options = { containers: (@workflow.containers if @workflow.respond_to?(:containers)),
                      floating_tags: (@workflow.floating_tags if @workflow.respond_to?(:floating_tags)) }.compact
          options.update(@workflow.branch_update_checks) if @workflow.respond_to?(:branch_update_checks)
          Workflow::Preflight.new(publisher: @publisher, provider: @provider, branch: branch, destinations: publication, **options).check!
        end
      end
    end

    def install_workflow_context_tasks
      install_preserve_task
      install_verify_artifact_task
      install_attestation_subjects_task
      install_capture_task
      install_resolve_task
      task(:restore) { restore_release_files }
      task(:configure) { with_failure_capture('release:workflow:configure') { Workflow::Environment.new(provider: @provider).configure! } }
    end

    def install_capture_task
      task(:capture) do
        with_failure_capture('release:workflow:capture') do
          capture_context = @provider.context(release: nil, task: 'release:workflow:capture', state: Workflow::State.new, workflow: @workflow)
          lifecycle(:capture, capture_context, after_context: -> { context('release:workflow:capture', preparing: true) }) do
            workflow_environment.capture!(package: @package)
          end
        end
      end
    end

    def install_resolve_task
      task(:resolve) do
        with_failure_capture('release:workflow:resolve') do
          lifecycle(:resolve_version, context('release:workflow:resolve', preparing: true), after_context: -> { context('release:workflow:resolve') }) do
            workflow_environment.resolve!(package: @package, publisher: @publisher, analysis: state.analysis)
          end
        end
      end
    end

    def install_preserve_task
      task(:preserve) do
        with_failure_capture('release:workflow:preserve') do
          raise 'Workflow must implement preserve! before publication' unless @workflow

          @workflow.preserve!(context('release:workflow:preserve'))
        end
      end
    end

    def install_verify_artifact_task
      task(:verify_artifact) do
        with_failure_capture('release:workflow:verify_artifact') do
          Workflow::RecoveryArtifact.new(provider: @provider).verify!(id: @provider.fetch('RELEASE_ARTIFACT_ID', ''))
        end
      end
    end

    def install_attestation_subjects_task
      task(:attestation_subjects) do
        with_failure_capture('release:workflow:attestation_subjects') do
          raise 'Workflow must implement attestation_subjects to use attestations.' unless @workflow.respond_to?(:attestation_subjects)

          release = context('release:workflow:attestation_subjects').release
          images = @workflow.respond_to?(:attestation_images) ? @workflow.attestation_images(release) : {}
          sbom = @workflow.attestation_sbom(release) if @workflow.respond_to?(:attestation_sbom)
          Workflow::Attestation.new(provider: @provider).write!(@workflow.attestation_subjects(release), images: images, sbom: sbom)
        end
      end
    end

    # Where the run publishes; a prerelease channel lists its own places.
    def publication
      @workflow.respond_to?(:publication) ? @workflow.publication : %i[github rubygems]
    end

    def registry_publication?
      publication.include?(:rubygems)
    end

    # A channel run prepares the version capture computed; the channel is checked first, so an undeclared one names the declared ones.
    def check_channel_version!(selected)
      return unless selected.empty? && Version::Channel.name?(@provider.fetch('INPUT_VERSION', ''))

      channel = workflow_environment.channel
      raise ArgumentError, "version #{channel} names a prerelease channel, but capture computed no RELEASE_CHANNEL_VERSION"
    end

    def workflow_environment
      @workflow.respond_to?(:environment) ? @workflow.environment : Workflow::Environment.new(provider: @provider)
    end

    def install_publish_task
      desc 'Run the release publication callback'
      task :publish do
        with_failure_capture('release:publish') do
          next unless @publish

          ctx = context('release:publish')
          lifecycle(:authenticate, ctx) { @publisher.authenticate!(provider: @provider) } if registry_publication? && !@workflow&.published?(ctx.release)
          @publish.call(ctx)
        end
      end
    end

    def install_result_tasks
      install_success_task
      desc 'Run the release failure callback'
      task :failure do
        next unless @failure || lifecycle_hooks?(:failure)

        failure = failure_context
        lifecycle(:failure, failure.context.with(failure: failure)) { @failure&.call(failure) }
      end
    end

    def install_success_task
      desc 'Run the release success callback'
      task :success do
        next unless @success || lifecycle_hooks?(:success)

        with_failure_capture('release:success') do
          ctx = context('release:success')
          lifecycle(:success, ctx) { @success&.call(ctx) }
        end
      end
    end

    def install_callback_tasks
      install_prepare_task
      install_bump_task
    end

    def install_prepare_task
      desc 'Run the release preparation callback'
      task(:prepare) do
        with_failure_capture('release:prepare') do
          execution = context('release:prepare', preparing: true)
          @prepare&.call(execution)
        end
      end
    end

    def install_bump_task
      desc 'Run the next development iteration preparation callback'
      task(:bump) do
        with_failure_capture('release:bump') do
          execution = context('release:bump')
          @bump&.call(execution)
        end
      end
    end

    def context(task, preparing: false)
      snapshot = state.snapshot
      release = release_context(preparing: preparing, **snapshot, validating: task == 'release:validate')
      @provider.context(release: release, task: task, state: state, workflow: @workflow, analysis: snapshot.fetch(:analysis), release_notes: snapshot.fetch(:release_notes))
    end

    def state
      path = @provider.fetch('RELEASE_STATE_FILE', nil)
      if !defined?(@state) || @state_path != path
        @state_path = path
        @state = Workflow::State.new(path: path)
      end
      @state
    end

    def release_context(preparing: false, analysis: nil, next_version: nil, release_notes: nil, validating: false)
      gemspec_version = @provider.fetch('GEMSPEC_VERSION')
      version = preparing ? preparation_version(gemspec_version, analysis: analysis, validating: validating) : @provider.fetch('RELEASE_VERSION')
      date = @provider.fetch('RELEASE_DATE')
      analysis&.check!(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: Workflow::Environment.selected_version(@provider), version: validating ? nil : version)
      validate_context_versions(version, gemspec_version)
      raise ArgumentError, 'release date is required in YYYY-MM-DD format' unless date.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      Release.new(version: version, gemspec_version: gemspec_version, date: Date.iso8601(date), next_version: next_version, notes: analysis&.notes || release_notes)
    end

    def preparation_version(gemspec_version, analysis: nil, validating: false)
      if analysis
        return analysis.version if analysis.release?
        return gemspec_version if validating

        raise ArgumentError, 'semantic analysis selected no release'
      end
      selected = Workflow::Environment.selected_version(@provider)
      check_channel_version!(selected)

      selected.empty? ? gemspec_version : selected
    end

    def failure_context
      phase = @provider.fetch('RELEASE_FAILED_STEP_ID', 'unknown')
      error = Workflow::Failure.error_for(phase, provider: @provider) unless phase == 'unknown'
      safe_state, snapshot = failure_snapshot
      execution = @provider.context(release: failure_release_context(**snapshot), task: 'release:failure', state: safe_state, workflow: @workflow,
                                    analysis: snapshot.fetch(:analysis), release_notes: snapshot.fetch(:release_notes))
      ReleaseFailure.new(phase: phase, error: error, context: execution)
    end

    def failure_release_context(analysis: nil, next_version: nil, release_notes: nil)
      gemspec_version = @provider.fetch('GEMSPEC_VERSION', nil)
      date = @provider.fetch('RELEASE_DATE', '')
      return unless gemspec_version && date.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      version = @provider.fetch('RELEASE_VERSION', '')
      version = preparation_version(gemspec_version, analysis: analysis) if version.empty?
      validate_context_versions(version, gemspec_version)
      Release.new(version: version, gemspec_version: gemspec_version, date: Date.iso8601(date), next_version: next_version, notes: analysis&.notes || release_notes)
    rescue ArgumentError
      nil
    end

    def failure_snapshot
      [state, state.snapshot]
    rescue ArgumentError, JSON::ParserError, SystemCallError => e
      warn "Unable to read release state for failure callback: #{e.message}"
      safe_state = Workflow::State.new
      [safe_state, safe_state.snapshot]
    end

    def with_failure_capture(task)
      yield
    rescue StandardError => e
      details = @workflow.respond_to?(:failure_details) ? @workflow.failure_details(e) : {}
      Workflow::Failure.capture!(@provider.step_id(task), e, provider: @provider, **details)
      restore_release_files
      raise
    end

    def restore_release_files
      @workflow.restore_release! if @workflow.respond_to?(:restore_release!)
    rescue StandardError => e
      warn "Restoring the release files failed. #{e.message}"
    end

    def lifecycle(stage, ctx, **, &)
      return yield unless @workflow.respond_to?(:run_stage)

      @workflow.run_stage(stage, ctx, **, &)
    end

    def lifecycle_hooks?(stage)
      @workflow.respond_to?(:hooks?) && @workflow.hooks?(stage)
    end

    def validate_context_versions(*versions)
      pattern = Version::Components::WITH_PRERELEASE
      versions.compact.each do |value|
        raise ArgumentError, "invalid version: #{value.inspect}; #{Version::Components::MESSAGE}" unless value.is_a?(String) && pattern.match?(value)
      end
    end
  end
end
