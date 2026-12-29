# frozen_string_literal: true

require_relative 'ruby_gem'
require_relative '../semantic_release'
require_relative '../changelog/generated'

module RubyGemRelease
  module Workflow
    class SemanticRubyGem < RubyGem
      attr_reader :semantic_release

      # next_version: nil, the default, skips the development iteration; :patch, :minor, or :major bumps that part.
      def initialize(semantic_release: SemanticRelease.new, changelog: Changelog::Generated.new, next_version: DEFAULT_NEXT_VERSION, branches: nil, **options)
        next_version = nil if next_version.equal?(DEFAULT_NEXT_VERSION)
        check_next_version!(next_version)
        raise ArgumentError, 'semantic releases run only from the default branch and do not accept branches' unless branches.nil?
        raise ArgumentError, 'semantic releases generate their own notes and do not accept a release notes generator' if changelog.respond_to?(:generate_notes)
        raise ArgumentError, 'semantic releases do not support prerelease channels; use Workflow::RubyGem' if options.key?(:channels)

        @semantic_release = semantic_release
        super(changelog: changelog, next_version: next_version, **options)
        check_changelog!
      end

      def environment
        Environment.new(provider: @provider, unsupported: 'Workflow::SemanticRubyGem', sbom: @sbom, semantic: true, **git_options)
      end

      private

      def semantic?
        true
      end

      def check_changelog!
        return unless source_commit? && @changelog

        raise ArgumentError, 'tag_updates: :none releases the source commit as it is, so a semantic release needs changelog: nil, or changelog-format "disabled" in rgr.json'
      end

      def check_next_version!(next_version)
        raise ArgumentError, 'next_version must be nil, :patch, :minor, or :major' unless next_version.nil? || NEXT_VERSIONS.map(&:to_s).include?(next_version.to_s)
      end

      def install_callbacks(tasks)
        tasks.validate { |ctx| validate_with_hooks(ctx) }
        tasks.prepare { |ctx| prepare_release(ctx) }
        install_result_callbacks(tasks)
        tasks.failure(&@failure) if @failure
      end

      def install_result_callbacks(tasks)
        tasks.publish { |ctx| with_decision(ctx) { publish(ctx) } }
        tasks.bump { |ctx| with_decision(ctx) { prepare_next(ctx) } }
        tasks.success { |ctx| with_decision(ctx) { @success&.call(ctx) } }
      end

      def with_decision(ctx)
        checked_decision(ctx)
        yield
      end

      def validate_release(ctx)
        check_newer_version!(analyze!(ctx).version)
        @validate&.call(ctx)
      end

      # Analyzes once per run, before any edit, and records the decision for the later steps.
      def analyze!(ctx)
        check_stable!(ctx.release)
        decision = ctx.analysis || @semantic_release.analyze(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: Environment.selected_version(@provider), **analysis_options)
        ctx.record_analysis!(decision) unless ctx.analysis
        raise ArgumentError, 'Nothing to release: no release-eligible commits' unless decision.release?

        decision
      end

      def analysis_options
        @branch_updates == :push ? {} : { tag_only: true }
      end

      # The notes come from commits, so no section of the changelog is dated on the branch.
      def handwritten_changelog?
        false
      end

      # Versions come from stable release tags, so a prerelease is rejected before analysis.
      # A tag-only release ignores the version of the branch, which can be a placeholder.
      def check_stable!(release)
        versions = [*(release.gemspec_version unless tag_only?), @provider.fetch('INPUT_VERSION', '')].reject(&:empty?)
        prerelease = versions.find { |value| Version::Components.prerelease?(value) }
        return unless prerelease

        raise ArgumentError, "semantic releases do not support prerelease versions such as #{prerelease}; release prereleases with Workflow::RubyGem"
      end

      def checked_decision(ctx)
        raise ArgumentError, 'semantic release requires a persisted release decision' unless ctx.analysis&.release?

        ctx.analysis.check!(head: @provider.fetch('SOURCE_COMMIT'), explicit_version: Environment.selected_version(@provider), version: ctx.release.version)
        ctx.analysis
      end

      def prepare_release(ctx)
        unless ctx.analysis
          analyze!(ctx)
          ctx = ctx.refresh
        end
        checked_decision(ctx)
        super
      end

      def prepare_release_files(release)
        set_version!(release)
        @changelog&.release!(release)
      end
    end
  end
end
