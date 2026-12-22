# frozen_string_literal: true

require_relative 'release_hook_context/step'
require_relative 'release'

module RubyGemRelease
  class ReleaseHookContext
    attr_reader :release, :step, :steps, :workflow, :run, :analysis, :release_notes, :stage, :hook, :hook_index, :failure

    def self.step_id(task)
      task
    end

    def initialize(release:, task:, state:, workflow: nil, step: Step.new(id: task), steps: {}, run: nil, analysis: state&.analysis,
                   release_notes: state&.release_notes)
      @release = release
      @workflow = workflow
      @state = state
      @step = step
      @steps = steps.dup.freeze
      @run = run
      @analysis = analysis
      @release_notes = release_notes
      freeze
    end

    def record_next_version!(version)
      @state.record_next_version!(version)
    end

    def record_analysis!(decision)
      @state.record_analysis!(decision)
    end

    def record_release_notes!(notes)
      @state.record_release_notes!(notes)
    end

    def with(release: @release, analysis: @analysis, release_notes: @release_notes, stage: nil, hook: nil, hook_index: nil, failure: @failure)
      copy = dup
      { release: release, analysis: analysis, release_notes: release_notes, stage: stage, hook: hook, hook_index: hook_index, failure: failure }.each do |name, value|
        copy.instance_variable_set("@#{name}", value)
      end
      copy.freeze
    end

    def refresh
      snapshot = @state.snapshot
      analysis = snapshot.fetch(:analysis)
      release_notes = snapshot.fetch(:release_notes)
      release = if @release
                  Release.new(version: analysis&.version || @release.version, gemspec_version: @release.gemspec_version, date: @release.date,
                              next_version: snapshot.fetch(:next_version), notes: analysis&.notes || release_notes || @release.notes)
                end
      with(release: release, analysis: analysis, release_notes: release_notes)
    end
  end
end
