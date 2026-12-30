# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/trusted_publishers/setup'
require 'ruby-gem-release/changelog'
require 'ruby-gem-release/workflow/ruby_gem'
require 'tmpdir'
require 'stringio'

RSpec.describe RubyGemRelease::TrustedPublishers::Setup do
  subject(:setup) { described_class.new(environment: environment, input: input, output: output) }

  let(:environment) { { 'RUBYGEMS_API_KEY' => 'secret-key' } }
  let(:input) { StringIO.new }
  let(:output) { StringIO.new }
  let(:requests) { [] }
  let(:responses) { [] }

  def publisher
    { 'id' => 7, 'trusted_publisher_type' => 'OIDC::TrustedPublisher::GitHubAction',
      'trusted_publisher' => { 'repository_owner' => 'acme', 'repository_name' => 'widget', 'workflow_filename' => 'release.yml',
                               'environment' => 'release', 'workflow_repository_owner' => 'dblock', 'workflow_repository_name' => 'ruby-gem-release' } }
  end

  around do |example|
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.write('widget.gemspec', <<~RUBY)
          Gem::Specification.new do |s|
            s.name = 'widget'
            s.version = '1.0.0'
            s.authors = ['A']
            s.summary = 'Widget.'
            s.metadata = { 'source_code_uri' => 'https://github.com/acme/widget' }
          end
        RUBY
        example.run
      end
    end
  end

  before do
    allow(Net::HTTP).to receive(:start) do |_host, _port, **_options, &block|
      http = instance_double(Net::HTTP)
      allow(http).to receive(:request) do |request|
        requests << request
        responses.shift || raise('Unexpected request')
      end
      block.call(http)
    end
  end

  def response(code, body)
    Net::HTTPResponse::CODE_TO_OBJ.fetch(code).new('1.1', code, 'Response').tap do |result|
      allow(result).to receive(:body).and_return(body.is_a?(String) ? body : JSON.generate(body))
    end
  end

  it 'adds the publisher of the reusable workflow', :aggregate_failures do
    responses.push(response('200', []), response('201', publisher))

    setup.add

    expect(requests.map(&:method)).to eq(%w[GET POST])
    expect(requests.last.path).to eq('/api/v1/gems/widget/trusted_publishers')
    expect(requests.last['Authorization']).to eq('secret-key')
    expect(requests.last['OTP']).to be_nil
    expect(JSON.parse(requests.last.body)).to eq('trusted_publisher_type' => 'OIDC::TrustedPublisher::GitHubAction',
                                                 'trusted_publisher' => publisher['trusted_publisher'])
    expect(output.string).to eq("widget now trusts acme/widget with workflow release.yml and environment release, from the reusable workflow of dblock/ruby-gem-release.\n")
  end

  it 'adds nothing when the gem already trusts the publisher', :aggregate_failures do
    responses.push(response('200', [publisher]))

    setup.add

    expect(requests.map(&:method)).to eq(%w[GET])
    expect(output.string).to start_with('widget already trusts acme/widget')
  end

  def workflow_file(name, content)
    FileUtils.mkdir_p('.github/workflows')
    File.write(".github/workflows/#{name}", content)
  end

  def trusted_values
    responses.push(response('200', []), response('201', publisher))
    setup.add
    JSON.parse(requests.last.body)['trusted_publisher']
  end

  it 'trusts the called file, whatever the calling workflow is named' do
    workflow_file('publish.yml', "jobs:\n  release:\n    uses: dblock/ruby-gem-release/.github/workflows/release.yml@v1\n")

    expect(trusted_values).to include('workflow_filename' => 'release.yml', 'workflow_repository_name' => 'ruby-gem-release')
  end

  it 'trusts a release.yml that publishes itself' do
    workflow_file('release.yml', "steps:\n- run: bundle exec rake release\n")

    expect(trusted_values.keys).not_to include('workflow_repository_owner')
  end

  it 'asks for WORKFLOW when no file publishes through the default' do
    workflow_file('publish.yml', "steps:\n- run: bundle exec rake release\n")

    expect { setup.add }.to raise_error(ArgumentError, /Set WORKFLOW/)
  end

  it 'trusts another environment of the reusable workflow' do
    environment['ENVIRONMENT'] = 'versioned-release'

    expect(trusted_values).to include('environment' => 'versioned-release', 'workflow_filename' => 'release.yml', 'workflow_repository_name' => 'ruby-gem-release')
  end

  it 'leaves the workflow repository blank for a workflow that publishes itself' do
    workflow_file('publish.yaml', "steps:\n- run: bundle exec rake release\n")
    environment.merge!('WORKFLOW' => 'publish.yaml', 'ENVIRONMENT' => 'production')
    responses.push(response('200', [publisher]), response('201', publisher))

    setup.add

    expect(JSON.parse(requests.last.body)['trusted_publisher'])
      .to eq('repository_owner' => 'acme', 'repository_name' => 'widget', 'workflow_filename' => 'publish.yaml', 'environment' => 'production')
  end

  it 'asks for a one-time code only when RubyGems does', :aggregate_failures do
    environment['GEM_HOST_OTP_CODE'] = '123456'
    responses.push(response('401', 'You have enabled multifactor authentication but your request doesn\'t have the correct OTP code.'), response('200', []), response('201', publisher))

    setup.add

    expect(requests.map { |request| request['OTP'] }).to eq([nil, '123456', '123456'])
    expect(output.string).not_to include('secret-key', '123456')
  end

  it 'prompts for the code on a terminal' do
    allow(input).to receive_messages(tty?: true, gets: "654321\n")
    responses.push(response('401', 'OTP missing'), response('200', []))

    setup.list

    expect(requests.last['OTP']).to eq('654321')
  end

  it 'explains how to give the code without a terminal' do
    responses.push(response('401', 'OTP missing'))

    expect { setup.list }.to raise_error(/GEM_HOST_OTP_CODE/)
  end

  it 'lists publishers', :aggregate_failures do
    responses.push(response('200', [publisher]))
    setup.list
    expect(output.string).to start_with('widget trusts acme/widget with workflow release.yml')

    responses.push(response('200', []))
    setup.list
    expect(output.string).to end_with("widget has no trusted publisher.\n")
  end

  it 'points a new gem at the pending publisher page' do
    responses.push(response('404', 'This rubygem could not be found.'))

    expect { setup.add }.to raise_error(%r{no gem named widget\. .*https://rubygems\.org/profile/oidc/pending_trusted_publishers with repository_owner=acme})
  end

  it 'says how to see the pending publisher values when listing a new gem' do
    environment.merge!('GEM_NAME' => 'typo', 'WORKFLOW' => 'bad/path')
    responses.push(response('404', 'This rubygem could not be found.'))

    expect { setup.list }.to raise_error(/no gem named typo\. .*DRY_RUN=true/)
  end

  {
    'a homepage' => "s.homepage = 'https://github.com/acme/widget'",
    'the origin remote' => ''
  }.each do |source, line|
    it "infers the repository from #{source}" do
      File.write('widget.gemspec', "Gem::Specification.new do |s|\n  s.name = 'widget'\n  s.version = '1'\n  #{line}\nend\n")
      system('git init --quiet && git remote add origin git@github.com:acme/widget.git', exception: true) if line.empty?

      expect(trusted_values).to include('repository_owner' => 'acme', 'repository_name' => 'widget')
    end
  end

  it 'stops when RubyGems rejects the code' do
    environment['GEM_HOST_OTP_CODE'] = '000000'
    responses.push(response('401', 'OTP missing'), response('401', 'OTP incorrect'))

    expect { setup.list }.to raise_error(/HTTP 401/)
  end

  it 'rejects an unreadable response', :aggregate_failures do
    responses.push(response('200', '<html>'), response('200', [{ 'id' => 1 }]))

    expect { setup.list }.to raise_error(/not JSON/)
    expect { setup.list }.to raise_error(/invalid trusted publisher list/)
  end

  it 'reports a refusal without the key', :aggregate_failures do
    responses.push(response('403', 'This API key cannot perform the specified action on this gem.'))

    expect { setup.add }.to raise_error(RuntimeError) do |error|
      expect(error.message).to include('HTTP 403', 'configure_trusted_publishers')
      expect(error.message).not_to include('secret-key')
    end
  end

  it 'reports a rejected publisher' do
    responses.push(response('200', []), response('422', { 'errors' => { 'base' => ['publisher already exists'] } }))

    expect { setup.add }.to raise_error(/HTTP 422.*publisher already exists/)
  end

  it 'contacts nothing on a dry run, and needs no key', :aggregate_failures do
    environment.replace('DRY_RUN' => 'true')

    setup.add

    expect(Net::HTTP).not_to have_received(:start)
    expect(output.string).to include('Would trust acme/widget', 'pending_trusted_publishers')
  end

  it 'reads the key from a file' do
    File.write('key', "file-key\n")
    environment.merge!('TOKEN_FILE' => 'key')
    responses.push(response('200', []))

    setup.list

    expect(requests.first['Authorization']).to eq('file-key')
  end

  it 'requires a key' do
    environment.replace('TOKEN_FILE' => 'missing')

    expect { setup.list }.to raise_error(/RUBYGEMS_API_KEY/)
  end

  {
    'GEM_NAME' => '../x', 'REPOSITORY' => 'widget', 'WORKFLOW' => 'ci/release.yml', 'ENVIRONMENT' => 'a b',
    'WORKFLOW_REPOSITORY' => 'dblock', 'DRY_RUN' => 'yes'
  }.each do |name, value|
    it "rejects an invalid #{name} before contacting RubyGems", :aggregate_failures do
      environment[name] = value

      expect { setup.add }.to raise_error(ArgumentError, /#{name}/)
      expect(Net::HTTP).not_to have_received(:start)
    end
  end

  describe 'advice about the rules of the release branch' do
    subject(:setup) { described_class.new(environment: environment, output: output, branch_updates: :push, branches: %w[main]) }

    before do
      advice = instance_double(RubyGemRelease::Workflow::BranchUpdatesAdvice, messages: ['main requires pull_request.'])
      allow(RubyGemRelease::Workflow::BranchUpdatesAdvice).to receive(:new).and_return(advice)
      responses.push(response('200', [publisher]))
    end

    it 'follows the publisher, for the repository that it names', :aggregate_failures do
      environment['REPOSITORY'] = 'acme/other'
      responses.push(response('201', publisher))
      allow(RubyGemRelease::GitHubAPI).to receive(:new).and_call_original
      setup.add
      expect(output.string).to end_with(".\nmain requires pull_request.\n")
      expect(RubyGemRelease::GitHubAPI).to have_received(:new).with(repository: 'acme/other')
      expect(RubyGemRelease::Workflow::BranchUpdatesAdvice).to have_received(:new).with(updates: :push, branches: %w[main], api: RubyGemRelease::GitHubAPI)
    end

    it 'does not fail when the rules cannot be read' do
      allow(RubyGemRelease::Workflow::BranchUpdatesAdvice).to receive(:new).and_raise(Errno::ENOENT, 'gh')
      setup.add
      expect(output.string).to match(%r{already trusts.*\nCould not read whether the rules of acme/widget let a release update its branch, so check them yourself\. .*set to none.*gh$})
    end

    it 'is left out of a dry run, a list, and tasks without the setting', :aggregate_failures do
      environment['DRY_RUN'] = 'true'
      setup.add
      environment.delete('DRY_RUN')
      setup.list
      responses.push(response('200', [publisher]))
      described_class.new(environment: environment, output: output).add
      expect(RubyGemRelease::Workflow::BranchUpdatesAdvice).not_to have_received(:new)
    end
  end

  it 'installs the tasks' do
    require 'ruby-gem-release/tasks'
    previous = Rake.application
    Rake.application = Rake::Application.new
    RubyGemRelease::Tasks.install

    expect(Rake::Task.tasks.map(&:name)).to include('release:trust:add', 'release:trust:list')
  ensure
    Rake.application = previous
  end

  it 'passes the settings of the standard workflow to the task', :aggregate_failures do
    require 'ruby-gem-release/tasks'
    previous = Rake.application
    Rake.application = Rake::Application.new
    workflow = RubyGemRelease::Workflow::RubyGem.new(version: RubyGemRelease::Version::RubyConstant.new(path: 'version.rb', constant: 'VERSION'), changelog: RubyGemRelease::Changelog::KeepAChangelog.new,
                                                     branch_updates: :pull_request, branches: %w[main])
    allow(described_class).to receive(:new).and_return(instance_double(described_class, add: nil))
    RubyGemRelease::Tasks.install(workflow: workflow)
    Rake::Task['release:trust:add'].invoke
    expect(described_class).to have_received(:new).with(branch_updates: :pull_request, branches: %w[main])
  ensure
    Rake.application = previous
  end
end
