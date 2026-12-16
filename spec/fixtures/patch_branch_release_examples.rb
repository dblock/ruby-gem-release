# frozen_string_literal: true

RSpec.shared_examples 'a patch branch release lifecycle' do
  def consumer_rakefile
    super.sub("  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,\n",
              "  changelog: RubyGemRelease::Changelog::KeepAChangelog.new,\n  branches: ['master', '0-1-stable'],\n")
  end

  before do
    run_git('-C', checkout, 'switch', '--quiet', '-c', '0-1-stable')
    run_git('-C', checkout, 'push', '--quiet', '-u', 'origin', '0-1-stable')
    run_git('-C', checkout, 'switch', '--quiet', 'master')
    run_git('-C', checkout, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.com', 'commit', '--quiet', '--allow-empty', '-m', 'Next line')
    run_git('-C', checkout, 'push', '--quiet', 'origin', 'master')
    run_git('-C', checkout, 'switch', '--quiet', '0-1-stable')
    environment['GITHUB_REF'] = 'refs/heads/0-1-stable'
  end

  it 'publishes and bumps on the patch branch without touching the default branch or the latest release', :aggregate_failures do
    master = run_git('--git-dir', remote, 'rev-parse', 'master')
    configure_inputs
    ['Capture Release Context', 'Validate Release', 'Prepare Release', 'Resolve Prepared Version', 'Checkpoint Release', 'Publish Release'].each { |name| run_phase(name) }
    release_commit = run_git('-C', checkout, 'rev-parse', 'HEAD')
    expect(run_git('--git-dir', remote, 'rev-parse', '0-1-stable')).to eq(release_commit)
    expect(run_git('--git-dir', remote, 'rev-parse', 'v0.1.0')).to eq(release_commit)
    ['Prepare Next Development Iteration', 'Run Release Success Callback'].each { |name| run_phase(name) }
    expect(JSON.parse(File.read(File.join(directory, 'success.json')))).to eq(%w[0.1.0 0.1.0 0.1.1])
    expect(run_git('-C', checkout, 'log', '-1', '--format=%s')).to eq('Prepare next development iteration, 0.1.1')
    expect(run_git('--git-dir', remote, 'rev-parse', '0-1-stable')).to eq(run_git('-C', checkout, 'rev-parse', 'HEAD'))
    expect(run_git('--git-dir', remote, 'rev-parse', 'master')).to eq(master)
    expect(run_git('-C', checkout, 'status', '--porcelain')).to eq('')
    artifact = File.join(directory, 'example-0.1.0.gem')
    publications = File.readlines(File.join(directory, 'publication.jsonl')).map { |line| JSON.parse(line) }
    expect(publications).to match([
                                    [Gem.ruby, '-S', 'gem', 'push', artifact],
                                    ['gh', 'release', 'create', 'v0.1.0', '--repo', 'owner/example', '--verify-tag',
                                     '--title', 'v0.1.0', '--latest=false', '--notes-file', a_string_ending_with('.md'), artifact]
                                  ])
  end

  it 'rejects a branch that is not listed before changing anything', :aggregate_failures do
    run_git('-C', checkout, 'switch', '--quiet', '-c', 'topic')
    environment['GITHUB_REF'] = 'refs/heads/topic'
    refs = run_git('--git-dir', remote, 'show-ref')
    configure_inputs
    expect { run_phase('Capture Release Context') }.to raise_error(/Releases must run from an explicitly allowed branch/)
    expect(run_git('--git-dir', remote, 'show-ref')).to eq(refs)
    expect(File).not_to exist(File.join(directory, 'publication.jsonl'))
  end
end
