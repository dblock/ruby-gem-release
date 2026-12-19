# frozen_string_literal: true

require_relative 'ruby_gem'
require_relative '../semantic_release'
require_relative '../changelog/generated'

module RubyGemRelease
  module Workflow
    class SemanticRubyGem < RubyGem
      attr_reader :semantic_release

      def initialize(semantic_release: SemanticRelease.new, changelog: Changelog::Generated.new, bump: false, branches: nil, **options)
        raise ArgumentError, 'bump must be true or false' unless [true, false].include?(bump)
        raise ArgumentError, 'semantic releases run only from the default branch and do not accept branches' unless branches.nil?
        raise ArgumentError, 'semantic releases generate their own notes and do not accept a release notes generator' if changelog.respond_to?(:generate_notes)
        raise ArgumentError, 'semantic releases do not support prerelease channels; use Workflow::RubyGem' if options.key?(:channels)

        @semantic_release = semantic_release
        @bump = bump
        super(changelog: changelog, **options)
      end

      def environment
        Environment.new(provider: @provider, unsupported: 'Workflow::SemanticRubyGem')
      end

      private

      def install_callbacks(tasks)
        tasks.validate { |ctx| validate_with_hooks(ctx) }
        tasks.prepare { |ctx| prepare_release(ctx) }
        install_result_callbacks(tasks)
        tasks.failure(&@failure) if @failure
      end

      def install_result_callbacks(tasks)
        tasks.publish { |ctx| with_decision(ctx) { publish(ctx) } }
        tasks.bump { |ctx| with_decision(ctx) { prepare_next(ctx) if @bump } }
        tasks.success { |ctx| with_decision(ctx) { @success&.call(ctx) } }
      end

      def with_decision(ctx)
        checked_decision(ctx)
        yield
      end

      def validate_release(ctx)
        check_stable!(ctx.release)
        decision = ctx.analysis || @semantic_release.analyze(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: @provider.fetch('INPUT_VERSION', ''))
        ctx.record_analysis!(decision) unless ctx.analysis
        raise ArgumentError, 'Nothing to release: no release-eligible commits' unless decision.release?

        @validate&.call(ctx)
      end

      # Versions come from stable release tags, so a prerelease is rejected before analysis.
      def check_stable!(release)
        versions = [release.gemspec_version, @provider.fetch('INPUT_VERSION', '')].reject(&:empty?)
        prerelease = versions.find { |value| Version::Components.prerelease?(value) }
        return unless prerelease

        raise ArgumentError, "semantic releases do not support prerelease versions such as #{prerelease}; release prereleases with Workflow::RubyGem"
      end

      def checked_decision(ctx)
        raise ArgumentError, 'semantic release requires a persisted release decision' unless ctx.analysis&.release?

        ctx.analysis.check!(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: @provider.fetch('INPUT_VERSION', ''), version: ctx.release.version)
        ctx.analysis
      end

      def prepare_release(ctx)
        checked_decision(ctx)
        super
      end

      def prepare_release_files(release)
        @version.set!(release.version)
        @changelog&.release!(release)
      end
    end
  end
end
