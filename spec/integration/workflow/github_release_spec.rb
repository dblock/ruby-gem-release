# frozen_string_literal: true

require 'spec_helper'
require_relative '../../fixtures/github_release_examples'
require_relative '../../fixtures/reviewed_release_examples'
require_relative '../../fixtures/patch_branch_release_examples'

RSpec.describe 'Workflow release lifecycle' do
  include_context 'with a GitHub release consumer'

  let(:workflow) { YAML.load_file('.github/workflows/release.yml') }

  def steps
    workflow.fetch('jobs').fetch('release').fetch('steps')
  end

  def inputs
    workflow.fetch(true).fetch('workflow_call').fetch('inputs')
  end

  it_behaves_like 'a local release lifecycle', '123'
  it_behaves_like 'a custom registry destination'
  it_behaves_like 'rejects empty release notes'
  it_behaves_like 'a failed publication'
  it_behaves_like 'repeating accepted publication'
  it_behaves_like 'a reviewed release lifecycle'
  it_behaves_like 'a patch branch release lifecycle'
end
