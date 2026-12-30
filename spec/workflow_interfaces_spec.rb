# frozen_string_literal: true

require 'spec_helper'
require 'yaml'
require 'open3'
require 'tmpdir'
require 'ruby-gem-release/workflow/attestation'

RSpec.describe 'Release interface contracts' do
  shared_examples 'a release interface' do
    it 'captures after setup, validates the prepared edits, and uses normal failure gating downstream' do
      setup = steps.index { |step| step['uses'].to_s.start_with?('ruby/setup-ruby@') }
      capture = steps.index { |step| step['id'] == 'capture' }
      validation = steps.index { |step| step['id'] == 'validate' }
      expect(capture).to be > setup
      expect(validation).to be > steps.index { |step| step['id'] == 'prepare' }
      expect(steps.index { |step| step['id'] == 'prepare' }).to be > capture
      %w[resolve_version test_release preserve publish
         upload_artifacts verify_release_artifacts next success].each do |id|
        step = steps.find { |item| item['id'] == id }
        expect(steps.index(step)).to be > validation
        expect(step.fetch('if', '${{ success() }}').delete_suffix(" && #{not_dry_run} }}").delete_suffix(' }}')).to eq('${{ success()').or eq("${{ #{not_dry_run}")
      end
    end

    it 'builds and preserves the release in a dry run, then stops before publication', :aggregate_failures do
      built = %w[check_release_prerequisites prepare validate resolve_version test_release preserve upload_artifacts]
      built.each { |id| expect(steps.find { |step| step['id'] == id }['if']).to be_nil }
      after = steps.drop(steps.index { |step| step['id'] == 'upload_artifacts' } + 1)
      expect(after.reject { |step| step['id'] == 'restore_release_files' }.map { |step| step['if'] }).to all(include(not_dry_run))
      expect(steps.find { |step| step['id'] == 'upload_artifacts' }.dig('with', 'name')).to start_with('${{ inputs.dry-run').and include("&& 'dry-run-' || '' }}release-gem-")
    end

    it 'checks the commit input after the checkout and before anything runs code of the project', :aggregate_failures do
      check = steps.index { |step| step['id'] == 'check_commit' }
      expect(steps[check - 1]['id']).to eq('checkout')
      expect(steps[check]).to include('if' => "${{ inputs.commit != '' }}", 'shell' => 'sh', 'env' => { 'RELEASE_COMMIT' => '${{ inputs.commit }}' })
      expect(steps[check].fetch('run')).not_to include('${{')
      expect(steps.take(check).map { |step| step['run'].to_s }).to all(satisfy { |run| !run.match?(/bundle|rake|ruby/) })
      expect(steps.index { |step| step['id'] == 'setup_ruby' }).to be > check
      expect(steps.find { |step| step['id'] == 'capture' }.dig('env', 'INPUT_COMMIT')).to eq('${{ inputs.commit }}')
    end

    it 'runs no callback when the commit check fails or does not run, because Ruby is then not set up', :aggregate_failures do
      after_failure = steps.select { |step| step['if'].to_s.match?(/failure\(\)|always\(\)|cancelled\(\)/) }
      expect(after_failure.map { |step| step['id'] }).to include('restore_release_files', 'determine_release_failure_phase', 'failure')
      expect(after_failure.map { |step| step['if'] }).to all(start_with("${{ failure() && steps.setup_ruby.outcome == 'success'"))
      expect(steps.find { |step| step['id'] == 'setup_ruby' }).not_to include('if', 'continue-on-error')
      expect(steps.find { |step| step['id'] == 'check_commit' }).not_to include('continue-on-error')
      expect(steps.find { |step| step['id'] == 'success' }.fetch('if')).to start_with('${{ success()')
    end

    context 'with a commit input' do
      let(:directory) { Dir.mktmpdir }
      let(:clone) { File.join(directory, 'clone') }
      let(:commits) { git('rev-list', '--reverse', 'master').split("\n") }

      before do
        system('git', 'init', '--quiet', '--initial-branch', 'master', File.join(directory, 'origin'), exception: true)
        %w[First Second Third].each { |message| git('commit', '--quiet', '--allow-empty', '--message', message) }
        git('switch', '--quiet', '--create', 'side', commits.first)
        git('commit', '--quiet', '--allow-empty', '--message', 'Side')
        git('switch', '--quiet', 'master')
        system('git', 'clone', '--quiet', File.join(directory, 'origin'), clone, exception: true)
      end

      after { FileUtils.remove_entry(directory) }

      def git(*arguments, checkout: File.join(directory, 'origin'))
        output, status = Open3.capture2e('git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', '-c', 'commit.gpgsign=false', '-C', checkout, *arguments)
        raise output unless status.success?

        output.strip
      end

      def check(commit, checkout: clone, at: commit, event: 'workflow_dispatch')
        git('switch', '--quiet', '--detach', at, checkout: checkout)
        values = ENV.to_h.slice('PATH', 'HOME').merge('RELEASE_COMMIT' => commit, 'GITHUB_EVENT_NAME' => event, 'GITHUB_SHA' => commits.last, 'GITHUB_REF_NAME' => 'master')
        command = steps.find { |step| step['id'] == 'check_commit' }.fetch('run')
        output, status = Open3.capture2e(values, 'sh', '-e', '-c', command, chdir: checkout, unsetenv_others: true)
        [status.success?, output[/^::error::(.*)$/, 1]]
      end

      it 'accepts every commit in the history of the dispatched commit' do
        expect(commits.map { |commit| check(commit) }).to eq([[true, nil]] * 3)
      end

      it 'refuses any event but a manual dispatch' do
        events = %w[push schedule workflow_run pull_request_target]
        expect(events.map { |event| check(commits[1], event: event) }).to all(eq([false, 'commit needs a manual dispatch.']))
      end

      it 'refuses a value that is not a full lowercase SHA' do
        values = ['master', 'HEAD', ' ', commits[1][0, 12], commits[1].upcase.tr('0-9', 'A'), "#{commits[1]}0", "#{commits[1]}\n", "$(touch #{directory}/injected)"]
        expect(values.map { |value| check(value, at: commits[1]) }).to all(eq([false, 'commit must be a full 40-character commit SHA in lowercase.']))
        expect(File).not_to exist(File.join(directory, 'injected'))
      end

      it 'refuses a commit that is not checked out' do
        expect(check(commits[1], at: commits.last)).to eq([false, "The checkout is at #{commits.last}, not at commit #{commits[1]}."])
      end

      it 'refuses a commit of another branch' do
        side = git('rev-parse', 'side')
        expect(check(side)).to eq([false, "Commit #{side} is not in the history of master at #{commits.last}."])
      end

      it 'refuses a commit when a shallow clone lacks the history' do
        shallow = File.join(directory, 'shallow')
        system('git', 'clone', '--quiet', '--depth', '1', "file://#{directory}/origin", shallow, exception: true)
        git('fetch', '--quiet', '--depth', '1', 'origin', commits.first, checkout: shallow)
        expect(check(commits.first, checkout: shallow)).to eq([false, "Commit #{commits.first} is not in the history of master at #{commits.last}."])
      end
    end

    it 'checks release prerequisites after capture, before validation, edits, or publication' do
      preflight = steps.find { |step| step['id'] == 'check_release_prerequisites' }
      expect(preflight.fetch('run')).to eq('bundle exec rake release:workflow:preflight')
      expect(preflight.dig('env', 'RELEASE_STEP_ID')).to eq('check_release_prerequisites')
      expect(preflight.dig('env', 'GH_TOKEN')).to eq('${{ github.token }}')
      expect(preflight.fetch('if', '${{ success() }}')).to eq('${{ success() }}')
      expect(steps.index(preflight)).to be > steps.index { |step| step['id'] == 'capture' }
      expect(steps.index(preflight)).to be < steps.index { |step| step['id'] == 'validate' }
    end

    it 'restores the release files after any failure, including a dry run, before reporting it' do
      restore = steps.find { |step| step['id'] == 'restore_release_files' }
      expect(restore.fetch('run')).to eq('bundle exec rake release:workflow:restore')
      expect(restore.fetch('if')).to eq("${{ failure() && steps.setup_ruby.outcome == 'success' }}")
      expect(steps.index(restore)).to be < steps.index { |step| step['id'] == 'determine_release_failure_phase' }
    end

    it 'passes the GitHub token to preparation, where generated release notes are requested, and to preservation, which downloads files, and to the next iteration, which opens a pull request' do
      %w[prepare preserve publish next].each do |id|
        expect(steps.find { |step| step['id'] == id }.dig('env', 'GH_TOKEN')).to eq('${{ github.token }}')
      end
    end

    it 'transports enclosing step identities and observed history to configurable commands' do
      steps.select { |step| step.dig('env', 'RELEASE_COMMAND') }.each do |step|
        expect(step.dig('env', 'RELEASE_STEP_ID')).to eq(step.fetch('id'))
        expect(step.dig('env', 'RELEASE_STEPS_JSON')).to eq('${{ toJSON(steps) }}')
      end
    end

    it 'prepares explicitly selected input artifacts before capture and preserves additional paths before publication' do
      preparation = steps.find { |step| step['id'] == 'prepare_input_artifacts' }
      expect(steps.index(preparation)).to be < steps.index { |step| step['id'] == 'capture' }
      first_task = steps.index { |step| %w[configure_release_inputs capture].include?(step['id']) }
      expect(steps.index(preparation)).to be < first_task
      expect(preparation.fetch('if')).to eq("${{ inputs.prepare-artifacts-command != '' }}")
      expect(preparation.dig('env', 'RELEASE_COMMAND')).to eq('${{ inputs.prepare-artifacts-command }}')
      expect(preparation.fetch('run')).to start_with('SOURCE_DATE_EPOCH="$(git log -1 --format=%ct)" ')
      preservation = steps.find { |step| step['id'] == 'upload_artifacts' }
      expect(preservation.dig('with', 'path')).to include('${{ inputs.artifacts }}', '${{ runner.temp }}/release.bundle')
    end

    it 'verifies the uploaded recovery artifact by its ID after the upload and before publication', :aggregate_failures do
      verification = steps.find { |step| step['id'] == 'verify_release_artifacts' }
      expect(verification.fetch('run')).to eq('bundle exec rake release:workflow:verify_artifact')
      expect(verification.fetch('env')).to eq('GH_TOKEN' => '${{ github.token }}', 'RELEASE_ARTIFACT_ID' => '${{ steps.upload_artifacts.outputs.artifact-id }}',
                                              'RELEASE_STEP_ID' => 'verify_release_artifacts')
      expect(steps.index(verification)).to eq(steps.index { |step| step['id'] == 'upload_artifacts' } + 1)
      expect(steps.index(verification)).to eq(steps.index { |step| step['id'] == 'list_attestation_subjects' } - 1)
    end

    it 'attests the verified release files only when asked, after artifact verification and right before publication', :aggregate_failures do
      ids = %w[verify_release_artifacts list_attestation_subjects attest_release_artifacts attest_release_sbom publish]
      first = steps.index { |step| step['id'] == ids.first }
      expect(steps[first, ids.size].map { |step| step['id'] }).to eq(ids)
      subjects, provenance, sbom, publication = steps[first + 1, 4]
      provenance_asked = "contains(inputs.attestations, 'build-provenance')"
      sbom_asked = "contains(inputs.attestations, 'sbom')"
      expect([subjects, provenance, sbom].map { |step| step.fetch('if') })
        .to eq(["(#{provenance_asked} || #{sbom_asked})", provenance_asked, sbom_asked].map { |asked| "${{ #{asked} && #{not_dry_run} }}" })
      expect(subjects.fetch('run')).to eq('bundle exec rake release:workflow:attestation_subjects')
      expect(subjects.dig('env', 'RELEASE_STEP_ID')).to eq('list_attestation_subjects')
      expect(publication.fetch('env')).to include(
        'RELEASE_ATTESTATIONS' => "${{ steps.attest_release_artifacts.outputs.attestation-id != '' && 'build-provenance' || '' }} " \
                                  "${{ steps.attest_release_sbom.outputs.attestation-id != '' && 'sbom' || '' }}",
        'RELEASE_ATTESTATION_URL' => '${{ steps.attest_release_artifacts.outputs.attestation-url }}',
        'RELEASE_SBOM_ATTESTATION_URL' => '${{ steps.attest_release_sbom.outputs.attestation-url }}'
      )
    end

    it 'signs the SBOM for the same subjects from a path that is never empty', :aggregate_failures do
      provenance, sbom = %w[attest_release_artifacts attest_release_sbom].map { |id| steps.find { |step| step['id'] == id } }
      subjects = { 'subject-checksums' => "${{ runner.temp }}/#{RubyGemRelease::Workflow::Attestation::FILE}" }
      expect([provenance, sbom].map { |step| step.fetch('uses') }).to all(eq('actions/attest@1e69f48acb82d1966a394da916b4c1698aa569d6'))
      expect(provenance.fetch('with')).to eq(subjects)
      expect(sbom.fetch('with')).to eq(subjects.merge('sbom-path' => "${{ runner.temp }}/#{RubyGemRelease::Workflow::Attestation::SBOM_FILE}"))
    end

    it 'requires artifacts before publication and handles failures after Ruby setup' do
      artifacts = steps.find { |step| step['id'] == 'upload_artifacts' }
      expect(artifacts.fetch('if', '')).not_to include('always()')
      expect(artifacts.dig('with', 'if-no-files-found')).to eq('error')
      expect(steps.index(artifacts)).to be > steps.index { |step| step['id'] == 'preserve' }
      expect(steps.index(artifacts)).to be < steps.index { |step| step['id'] == 'publish' }
      phase = steps.find { |step| step['id'] == 'determine_release_failure_phase' }
      failure = steps.find { |step| step['id'] == 'failure' }
      expect(phase.dig('env', 'RELEASE_STEPS_JSON')).to eq('${{ toJSON(steps) }}')
      expect(phase.fetch('run')).to eq('bundle exec rake release:workflow:failure_phase')
      expect(steps.index(phase)).to be < steps.index(failure)
      expect(failure.fetch('if')).to include("failure() && steps.setup_ruby.outcome == 'success'")
      expect(failure.dig('env', 'RELEASE_FAILED_STEP_ID')).to be_nil
      success = steps.find { |step| step['id'] == 'success' }
      expect(success.fetch('if')).to eq("${{ success() && #{not_dry_run} }}")
      expect(steps.index(success)).to be > steps.index { |step| step['id'] == 'next' }
    end

    it 'propagates validation command errors without interpreting an output decision' do
      Dir.mktmpdir do |directory|
        _output, _error, status = run_step('validate', directory: directory, command: 'echo invalid >&2; exit 7')
        expect(status.exitstatus).to eq(7)
        expect(File.read(File.join(directory, 'output'))).to eq('')
        expect(File).not_to exist(File.join(directory, 'summary'))
      end
    end

    it 'accepts a successful validation command without any output protocol' do
      Dir.mktmpdir do |directory|
        _output, error, status = run_step('validate', directory: directory, command: 'true')
        expect(status.success?).to be(true), error
        expect(File.read(File.join(directory, 'output'))).to eq('')
      end
    end

    it 'propagates a custom command failure through the actual shell wrapper' do
      Dir.mktmpdir do |directory|
        _output, _error, status = run_step('prepare', directory: directory, command: 'exit 7')
        expect(status.exitstatus).to eq(7)
      end
    end

    it 'invokes configured validators on every attempt' do
      prepare = steps.find { |step| step['id'] == 'prepare' }
      expect(prepare['if']).to be_nil
      Dir.mktmpdir do |directory|
        command = 'echo ran >> "$RUNNER_TEMP/validated"'
        2.times do
          _output, error, status = run_step('validate', directory: directory, command: command)
          expect(status.success?).to be(true), error
          expect(File.read(File.join(directory, 'output'))).to eq('')
        end
        expect(File.read(File.join(directory, 'validated'))).to eq("ran\nran\n")
        _output, _error, status = run_step('validate', directory: directory, command: 'exit 7')
        expect(status.exitstatus).to eq(7)
      end
    end
  end

  def run_step(id, directory:, command: '')
    values = ENV.to_h.slice('PATH', 'HOME', 'TMPDIR').merge(
      'RUNNER_TEMP' => directory, 'RELEASE_COMMAND' => command,
      'GITHUB_ENV' => File.join(directory, 'environment'), 'GITHUB_OUTPUT' => File.join(directory, 'output'),
      'GITHUB_STEP_SUMMARY' => File.join(directory, 'summary')
    )
    File.write(values.fetch('GITHUB_ENV'), '')
    File.write(values.fetch('GITHUB_OUTPUT'), '')
    step = steps.find { |item| item['id'] == id }
    Open3.capture3(values, 'bash', '-euo', 'pipefail', '-c', step.fetch('run'), unsetenv_others: true)
  end

  context 'with the reusable workflow' do
    let(:workflow) { YAML.load_file('.github/workflows/release.yml') }
    let(:steps) { workflow.fetch('jobs').fetch('release').fetch('steps') }

    let(:not_dry_run) { '!inputs.dry-run' }

    it_behaves_like 'a release interface'

    it 'keeps attestations off by default' do
      expect(workflow.dig(true, 'workflow_call', 'inputs', 'attestations')).to include('type' => 'string', 'default' => '')
      expect(workflow.dig('jobs', 'release', 'env', 'INPUT_ATTESTATIONS')).to eq('${{ inputs.attestations }}')
    end

    it 'releases a channel named by the version in its own concurrency group, from the commit CI tested', :aggregate_failures do
      expect(workflow.dig(true, 'workflow_call', 'inputs', 'version', 'description')).to include('declared prerelease channel such as next')
      expect(workflow.dig(true, 'workflow_call', 'inputs').keys).not_to include('prerelease-channel')
      expect(workflow.dig('concurrency', 'group')).to eq("ruby-gem-release-${{ github.repository }}${{ inputs.version >= 'a' && format('-{0}', inputs.version) || github.event_name == 'workflow_run' && contains(inputs.version, '.pre.') && '-channel-build' || '' }}")
      source = steps[steps.index { |step| step['id'] == 'checkout' } - 1]
      expect(source).to include('name' => 'Check Channel Source')
      expect(source.fetch('if')).to include("(inputs.version >= 'a' || contains(inputs.version, '.pre.')) && github.event_name == 'workflow_run'", "github.event.workflow_run.event != 'push' || github.event.workflow_run.head_repository.full_name != github.repository")
      checkout = steps.find { |step| step['id'] == 'checkout' }
      expect(checkout.fetch('with')).to include('fetch-depth' => 0, 'ref' => "${{ inputs.commit || (inputs.version >= 'a' || contains(inputs.version, '.pre.')) && github.event.workflow_run.head_sha || '' }}")
    end

    it 'returns the URL of the release pull request' do
      expect(workflow.dig(true, 'workflow_call', 'outputs', 'pull-request', 'value')).to eq('${{ jobs.release.outputs.pull-request }}')
      expect(workflow.dig('jobs', 'release', 'outputs', 'pull-request')).to eq('${{ steps.next.outputs.pull-request }}')
    end

    it 'passes the configured timezone to the release job' do
      expect(workflow.dig('jobs', 'release', 'env', 'TZ')).to eq('${{ inputs.timezone }}')
    end

    it 'installs and runs every job in the selected Gemfile', :aggregate_failures do
      expect(workflow.fetch(true).dig('workflow_call', 'inputs', 'gemfile')).to include('type' => 'string', 'default' => 'Gemfile')
      expect(workflow.dig('jobs', 'release', 'env', 'BUNDLE_GEMFILE')).to eq('${{ inputs.gemfile }}')
    end

    it 'runs in the release environment unless the caller chooses another', :aggregate_failures do
      expect(workflow.dig(true, 'workflow_call', 'inputs', 'environment')).to include('type' => 'string', 'default' => 'release')
      # Without the fallback, an empty input would skip the environment and its reviewers.
      expect(workflow.dig('jobs', 'release', 'environment')).to eq("${{ inputs.environment || 'release' }}")
    end

    it 'runs a dry run as the release job', :aggregate_failures do
      expect(workflow.dig(true, 'workflow_call', 'inputs', 'dry-run')).to include('type' => 'boolean', 'default' => false)
      expect(workflow.fetch('jobs').keys).to eq(['release'])
      expect(workflow.dig('jobs', 'release')).not_to have_key('if')
    end

    context 'with runner options' do
      let(:system_setup) { steps.find { |step| step['id'] == 'set_up_system' } }

      def run_system_setup(command, environment = {})
        values = ENV.to_h.slice('PATH', 'HOME').merge(system_setup.fetch('env')).merge('RELEASE_SYSTEM_SETUP' => command).merge(environment)
        Open3.capture3(values, 'sh', '-e', '-c', system_setup.fetch('run'), unsetenv_others: true)
      end

      it 'keeps ubuntu-latest without a container by default', :aggregate_failures do
        inputs = workflow.dig(true, 'workflow_call', 'inputs')
        expect(inputs.fetch('runs-on')).to include('type' => 'string', 'default' => 'ubuntu-latest')
        expect(inputs.fetch('container')).to include('type' => 'string', 'default' => '')
        expect(inputs.fetch('system-setup-command')).to include('type' => 'string', 'default' => '')
        expect(workflow.dig('jobs', 'release')).to include('runs-on' => '${{ inputs.runs-on }}', 'container' => '${{ inputs.container }}')
      end

      it 'refuses self-hosted runners, keeps the container search path, and sets up the system before checkout', :aggregate_failures do
        first = steps.first(5)
        expect(first[0]).to include('if' => "${{ runner.environment != 'github-hosted' }}", 'shell' => 'sh')
        expect(first[0].fetch('run')).to include('exit 1')
        expect(first[1]).to include('if' => "${{ inputs.container != '' }}", 'shell' => 'sh', 'run' => 'echo "$PATH" >> "$GITHUB_PATH"')
        expect(first[2]).to eq(system_setup)
        expect(first[3]).to include('name' => 'Check Channel Source', 'shell' => 'sh')
        expect(first[4].fetch('uses')).to start_with('actions/checkout@')
        expect(system_setup).to include('if' => "${{ inputs.system-setup-command != '' }}", 'shell' => 'sh')
        expect(system_setup.fetch('env')).to eq('RELEASE_SYSTEM_SETUP' => '${{ inputs.system-setup-command }}')
      end

      it 'runs the system setup command with sh without runner credentials', :aggregate_failures do
        credentials = { 'ACTIONS_ID_TOKEN_REQUEST_TOKEN' => 'secret', 'ACTIONS_ID_TOKEN_REQUEST_URL' => 'https://example.test', 'ACTIONS_RUNTIME_TOKEN' => 'secret', 'KEPT' => 'kept' }
        output, error, status = run_system_setup('echo "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-none} ${ACTIONS_ID_TOKEN_REQUEST_URL:-none} ${ACTIONS_RUNTIME_TOKEN:-none} $KEPT"', credentials)
        expect(status.success?).to be(true), error
        expect(output).to eq("none none none kept\n")
      end

      it 'fails the job when the system setup command fails or uses an unset variable', :aggregate_failures do
        _output, _error, status = run_system_setup('false; echo unreachable')
        expect(status.exitstatus).to eq(1)
        _output, error, status = run_system_setup('echo "$UNSET_VARIABLE"')
        expect(status.success?).to be(false)
        expect(error).to include('UNSET_VARIABLE')
      end
    end

    it 'lets this repository dispatch a dry run of its own release' do
      caller = YAML.load_file('.github/workflows/publish.yml')
      expect(caller.dig(true, 'workflow_dispatch', 'inputs', 'dry-run')).to include('type' => 'boolean', 'default' => false)
      expect(caller.dig('jobs', 'release', 'with', 'dry-run')).to eq('${{ inputs.dry-run }}')
    end
  end

  context 'with the composite action' do
    let(:workflow) { YAML.load_file('action.yml') }
    let(:steps) { workflow.fetch('runs').fetch('steps') }

    let(:not_dry_run) { "inputs.dry-run != 'true'" }

    it_behaves_like 'a release interface'

    it 'returns the URL of the release pull request' do
      expect(workflow.dig('outputs', 'pull-request', 'value')).to eq('${{ steps.next.outputs.pull-request }}')
    end

    it 'accepts only true or false as dry-run, before anything else runs', :aggregate_failures do
      expect(workflow.dig('inputs', 'dry-run', 'default')).to eq('false')
      check = steps.first
      expect(check).to include('name' => 'Check Dry Run Input', 'env' => { 'INPUT_DRY_RUN' => '${{ inputs.dry-run }}' })
      statuses = ['true', 'false', 'yes', ''].map { |value| Open3.capture3({ 'INPUT_DRY_RUN' => value }, 'sh', '-e', '-c', check.fetch('run')).last.success? }
      expect(statuses).to eq([true, true, false, false])
    end

    it 'keeps attestations off by default and checks the input value', :aggregate_failures do
      expect(workflow.dig('inputs', 'attestations', 'default')).to eq('')
      expect(steps.find { |step| step['id'] == 'configure_release_inputs' }.dig('env', 'INPUT_ATTESTATIONS')).to eq('${{ inputs.attestations }}')
    end

    it 'checks out the commit CI tested for a channel named by the version', :aggregate_failures do
      expect(workflow.fetch('inputs').keys).not_to include('prerelease-channel')
      expect(steps.find { |step| step['id'] == 'checkout' }.dig('with', 'ref')).to eq("${{ inputs.commit || (inputs.version >= 'a' || contains(inputs.version, '.pre.')) && github.event.workflow_run.head_sha || '' }}")
      expect(steps[1]).to include('name' => 'Check Channel Source')
      expect(steps[1].fetch('if')).to include("github.event.workflow_run.event != 'push' || github.event.workflow_run.head_repository.full_name != github.repository")
      expect(steps[2]['id']).to eq('checkout')
    end

    it 'passes the configured timezone to input configuration' do
      expect(steps.find { |step| step['id'] == 'configure_release_inputs' }.dig('env', 'TZ')).to eq('${{ inputs.timezone }}')
    end

    it 'exports a selected Gemfile before Ruby setup and rejects multiline values', :aggregate_failures do
      selection = steps.find { |step| step['id'] == 'select_gemfile' }
      expect(selection.fetch('if')).to eq("${{ inputs.gemfile != '' }}")
      expect(steps.index(selection)).to be < steps.index { |step| step['id'] == 'setup_ruby' }
      Dir.mktmpdir do |directory|
        environment = File.join(directory, 'environment')
        File.write(environment, '')
        values = ENV.to_h.slice('PATH').merge('GITHUB_ENV' => environment, 'RELEASE_GEMFILE' => 'gemfiles/release.gemfile')
        _output, error, status = Open3.capture3(values, 'bash', '-euo', 'pipefail', '-c', selection.fetch('run'), unsetenv_others: true)
        expect(status.success?).to be(true), error
        expect(File.read(environment)).to eq("BUNDLE_GEMFILE=gemfiles/release.gemfile\n")
        _output, error, status = Open3.capture3(values.merge('RELEASE_GEMFILE' => "Gemfile\nINJECTED=1"), 'bash', '-euo', 'pipefail', '-c', selection.fetch('run'), unsetenv_others: true)
        expect(status.success?).to be(false)
        expect(error).to include('single line')
        expect(File.read(environment)).to eq("BUNDLE_GEMFILE=gemfiles/release.gemfile\n")
      end
    end
  end

  it 'pins every external action and reusable workflow to a commit with its version as a comment', :aggregate_failures do
    references = Dir['.github/workflows/*.yml', 'action.yml'].flat_map do |path|
      File.readlines(path).filter_map { |line| [path, line.strip] if line.match?(/\A\s*-?\s*uses:\s/) }
    end
    expect(references).not_to be_empty
    references.reject { |_path, line| line.match?(%r{uses: \./}) }.each do |path, line|
      expect(line).to match(%r{\A-?\s*uses: [\w.-]+/[\w./-]+@[0-9a-f]{40} # v\d+(\.\d+)*\z}), "#{path}: #{line}"
    end
  end

  it 'cancels superseded pull request checks without grouping other runs', :aggregate_failures do
    %w[test lint package release-integration danger].each do |name|
      expect(YAML.load_file(".github/workflows/#{name}.yml").fetch('concurrency'))
        .to eq({ 'group' => '${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}', 'cancel-in-progress' => true }), name
    end
  end

  context 'with Danger reporting workflows' do
    let(:producer) { YAML.load_file('.github/workflows/danger.yml') }
    let(:commenter) { YAML.load_file('.github/workflows/danger-comment.yml') }

    it 'uses the released producer defaults with read-only permissions' do
      expect(producer.fetch(true).keys).to eq(['pull_request'])
      expect(producer.fetch('permissions')).to eq('contents' => 'read')
      job = producer.fetch('jobs').fetch('danger')
      expect(job.fetch('uses')).to eq('danger/danger-pr-comment/.github/workflows/danger-run.yml@645e89bcc7be89ee7e8362166110b05cbced8e59')
      expect(job.fetch('with')).not_to have_key('danger-args')
      expect(job).not_to have_key('secrets')
    end

    it 'delegates completed-run commenting without executing contribution code or posting empty reports' do
      expect(commenter.fetch(true)).to eq('workflow_run' => { 'workflows' => ['Danger'], 'types' => ['completed'] })
      expect(commenter.fetch('permissions')).to eq('actions' => 'read', 'issues' => 'write', 'pull-requests' => 'write')
      job = commenter.fetch('jobs').fetch('comment')
      expect(job).to eq('uses' => 'danger/danger-pr-comment/.github/workflows/danger-comment.yml@645e89bcc7be89ee7e8362166110b05cbced8e59', 'with' => { 'comment-empty' => false })
    end
  end
end
