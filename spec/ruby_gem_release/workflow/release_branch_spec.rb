# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/workflow/release_branch'

RSpec.describe RubyGemRelease::Workflow::ReleaseBranch do
  let(:values) { { 'SOURCE_REF' => 'refs/heads/1-2-stable', 'DEFAULT_BRANCH' => 'master' } }
  let(:provider) { RubyGemRelease::ExecutionProvider.new(environment: values) }

  def branch(branches = %w[master 1-2-stable])
    described_class.new(provider: provider, branches: branches)
  end

  it 'allows only the default branch without branches', :aggregate_failures do
    expect { branch(nil).check! }.to raise_error('Releases must run from the default branch')
    expect(branch(nil).name).to be_nil
    values['SOURCE_REF'] = 'refs/heads/master'
    expect { branch(nil).check! }.not_to raise_error
    expect(branch(nil).name).to be_nil
  end

  it 'allows exactly the listed branches and names the one that is not the default', :aggregate_failures do
    expect { branch.check! }.not_to raise_error
    expect(branch.name).to eq('1-2-stable')
    values['SOURCE_REF'] = 'refs/heads/master'
    expect { branch.check! }.not_to raise_error
    expect(branch.name).to be_nil
    expect { branch(['1-2-stable']).check! }.to raise_error('Releases must run from an explicitly allowed branch')
  end

  it 'rejects unlisted branches, tags, and longer names', :aggregate_failures do
    %w[refs/heads/topic refs/tags/1-2-stable refs/heads/1-2-stable/more].each do |ref|
      values['SOURCE_REF'] = ref
      expect { branch.check! }.to raise_error(/explicitly allowed branch/)
      expect(branch.name).to be_nil
    end
  end

  it 'names no branch when the ref is unknown, and still requires one to release', :aggregate_failures do
    values.delete('SOURCE_REF')
    expect(branch.name).to be_nil
    expect { branch.check! }.to raise_error(KeyError)
  end

  it 'names a listed branch when the default branch is unknown' do
    values.delete('DEFAULT_BRANCH')
    expect(branch.name).to eq('1-2-stable')
  end

  it 'requires a nonempty array of valid branch names', :aggregate_failures do
    [[], '1-2-stable', [1], [nil]].each do |branches|
      expect { branch(branches) }.to raise_error(ArgumentError, 'branches must be a nonempty array of explicit branch names')
    end
    ['bad..name', '*-stable'].each { |name| expect { branch([name]) }.to raise_error(/not a valid branch name/) }
  end

  it 'keeps its own copy of the branches' do
    branches = ['master']
    subject = branch(branches)
    branches << '1-2-stable'
    expect { subject.check! }.to raise_error(/explicitly allowed branch/)
  end
end
