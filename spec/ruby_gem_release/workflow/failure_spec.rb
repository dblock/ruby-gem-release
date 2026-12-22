# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/failure'
require 'tmpdir'

RSpec.describe RubyGemRelease::Workflow::Failure do
  around do |example|
    original = ENV.to_h
    directory = Dir.mktmpdir
    ENV.update('GITHUB_ACTIONS' => 'true', 'RUNNER_TEMP' => directory, 'GITHUB_ENV' => File.join(directory, 'environment'))
    File.write(ENV.fetch('GITHUB_ENV'), '')
    example.run
  ensure
    ENV.replace(original)
    FileUtils.remove_entry(directory)
  end

  it 'prefers the failed step with a captured exception when multiple steps fail' do
    ENV['RELEASE_STEPS_JSON'] = JSON.generate(
      'upload_artifacts' => { 'outcome' => 'failure' },
      'publish' => { 'outcome' => 'failure' }
    )
    described_class.capture!('publish', RuntimeError.new('publication failed'))
    described_class.phase!
    expect(File.read(ENV.fetch('GITHUB_ENV'))).to include("RELEASE_FAILED_STEP_ID=publish\n")
  end

  it 'uses an unmapped failed step ID without captured exception details' do
    ENV['RELEASE_STEPS_JSON'] = JSON.generate(
      'prepare' => { 'outcome' => 'success' },
      'custom_validation' => { 'outcome' => 'failure' }
    )
    described_class.phase!
    expect(File.read(ENV.fetch('GITHUB_ENV'))).to include("RELEASE_FAILED_STEP_ID=custom_validation\n")
  end

  it 'uses unknown when no step failed' do
    ENV['RELEASE_STEPS_JSON'] = JSON.generate('publish' => { 'outcome' => 'success' })
    described_class.phase!
    expect(File.read(ENV.fetch('GITHUB_ENV'))).to include("RELEASE_FAILED_STEP_ID=unknown\n")
  end

  it 'reconstructs a captured Ruby exception only for its failed phase' do
    original = ArgumentError.new('invalid release')
    original.set_backtrace(['release.rb:12'])
    described_class.capture!('prepare', original)
    error = described_class.error_for('prepare')
    expect(error).to have_attributes(original_class: 'ArgumentError', message: 'invalid release')
    expect(error.backtrace).to eq(original.backtrace)
    expect(described_class.error_for('publish')).to be_nil
  end
end
