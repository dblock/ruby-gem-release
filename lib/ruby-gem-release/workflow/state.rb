# frozen_string_literal: true

require 'json'
require 'tempfile'
require_relative '../version/ruby_constant'
require_relative '../semantic_release/decision'

module RubyGemRelease
  module Workflow
    class State
      KEYS = %w[analysis next_version release_notes].freeze

      def self.create!(directory:)
        file = Tempfile.create(['ruby-gem-release-state-', '.json'], directory)
        file.write(JSON.generate('next_version' => nil, 'analysis' => nil, 'release_notes' => nil))
        file.path
      ensure
        file&.close
      end

      def initialize(path: nil)
        @path = path unless path.to_s.empty?
        @next_version = nil
        @analysis = nil
        @release_notes = nil
      end

      def next_version
        snapshot.fetch(:next_version)
      end

      def analysis
        snapshot.fetch(:analysis)
      end

      def release_notes
        snapshot.fetch(:release_notes)
      end

      def snapshot
        return { next_version: @next_version, analysis: @analysis, release_notes: @release_notes }.freeze unless @path

        values, analysis = read_state
        { next_version: values.fetch('next_version')&.freeze, analysis: analysis, release_notes: values.fetch('release_notes')&.freeze }.freeze
      end

      def record_analysis!(decision)
        raise ArgumentError, 'analysis must be a semantic release decision' unless decision.is_a?(SemanticRelease::Decision)

        current = snapshot
        raise ArgumentError, 'semantic analysis is already recorded' if current.fetch(:analysis)
        raise ArgumentError, 'generated release notes require a numeric workflow' if current.fetch(:release_notes)

        if @path
          persist(attributes.merge('analysis' => decision.to_h))
        else
          @analysis = decision
        end
        decision
      end

      def record_release_notes!(notes)
        validate_release_notes(notes)
        current = snapshot
        raise ArgumentError, 'release notes are already recorded' if current.fetch(:release_notes)
        raise ArgumentError, 'generated release notes require a numeric workflow' if current.fetch(:analysis)

        if @path
          persist(attributes.merge('release_notes' => notes))
        else
          @release_notes = notes.dup.freeze
        end
        notes
      end

      def record_next_version!(version)
        validate_version(version)
        if @path
          persist(attributes.merge('next_version' => version))
        else
          @next_version = version.dup.freeze
        end
        version
      end

      private

      def attributes
        read_state.first
      end

      def read_state
        values = JSON.parse(File.read(@path))
        valid = values.is_a?(Hash) && values.keys.sort == KEYS
        raise ArgumentError, 'unsupported release state' unless valid

        validate_version(values['next_version']) unless values['next_version'].nil?
        validate_recorded_notes(values)
        raw_analysis = values['analysis']
        analysis = SemanticRelease::Decision.from_h(raw_analysis) unless raw_analysis.nil?
        [values, analysis]
      end

      def validate_recorded_notes(values)
        return if values['release_notes'].nil?

        validate_release_notes(values['release_notes'])
        raise ArgumentError, 'generated release notes require a numeric workflow' if values['analysis']
      end

      def persist(values)
        Tempfile.create(['.release-state-', '.json'], File.dirname(@path)) do |file|
          file.write(JSON.generate(values))
          file.close
          File.rename(file.path, @path)
        end
      end

      def validate_version(version)
        return if version.is_a?(String) && Version::Components::WITH_PRERELEASE.match?(version)

        raise ArgumentError, 'next version must be MAJOR.MINOR.PATCH or a prerelease'
      end

      def validate_release_notes(notes)
        raise ArgumentError, 'release notes must be a nonempty string' unless notes.is_a?(String) && !notes.strip.empty?
      end
    end
  end
end
