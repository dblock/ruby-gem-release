# frozen_string_literal: true

require 'spec_helper'
require 'find'
require 'timeout'
require 'ruby-gem-release/rspec'

RSpec.describe RubyGemRelease::RSpec::TaskRunner do
  include RubyGemRelease::RSpec

  around do |example|
    with_release_project do |project|
      @project = project
      project.write('Rakefile', <<~RUBY)
        task(:processes) { puts Process.ppid, Process.pid }
        task(:variables) { puts ENV.values_at('ADDED', 'CHANGED', 'REMOVED').inspect }
        task(:streams) { puts 'To output.'; warn 'To error.' }
        task(:reject) { puts 'To output.'; raise 'Rejected.' }
        task(:leave) { exit 3 }
        task(:kill) { Process.kill(:KILL, Process.pid) && sleep }
        task(:kill_parent) { Process.kill(:KILL, Process.ppid) }
        task(:slow) { sleep 2 }
        task(:undeclared) { Find.find('.') }
        task(:input) { puts $stdin.read.inspect, ARGV.inspect, Dir.pwd }
        task(:encoding) { puts Encoding.default_external }
      RUBY
      example.run
    end
  end

  attr_reader :project

  def processes
    project.run_task('processes').lines.map(&:to_i)
  end

  def parent
    processes.first
  end

  def with_gemfile(directory, content)
    File.join(directory, 'Gemfile').tap do |path|
      File.write(path, content)
      project.environment['BUNDLE_GEMFILE'] = path
    end
  end

  it 'runs each task in its own process, forked from one Rake process' do
    parents, tasks = Array.new(3) { processes }.transpose
    expect(parents.uniq.size).to eq(1)
    expect(parents).not_to include(Process.pid)
    expect(tasks.uniq.size).to eq(3)
  end

  it 'returns the standard output, and raises with both streams when the task fails' do
    expect(project.run_task('streams')).to eq("To output.\n")
    expect { project.run_task('reject') }.to raise_error(RuntimeError, /\ATo output\..*Rejected\./m)
    expect { project.run_task('missing') }.to raise_error(RuntimeError, /Don't know how to build task 'missing'/)
    expect(project.run_task('streams')).to eq("To output.\n")
  end

  it 'fails tasks that exit or are killed, and still runs the next one' do
    original = parent
    %w[leave kill].each { |name| expect { project.run_task(name) }.to raise_error(RuntimeError) }
    expect(JSON.parse(project.environment.fetch('RELEASE_TEST_FAILURES'))).to eq(['kill'])
    expect(parent).to eq(original)
  end

  it 'passes added, changed, and removed variables' do
    project.environment.update('CHANGED' => 'before', 'REMOVED' => 'before')
    expect(project.run_task('variables')).to eq("#{[nil, 'before', 'before'].inspect}\n")
    original = parent
    project.environment.update('ADDED' => 'after', 'CHANGED' => 'after').delete('REMOVED')
    expect(project.run_task('variables')).to eq("#{['after', 'after', nil].inspect}\n")
    expect(parent).to eq(original)
  end

  it 'gives a task no input, its own arguments, and its directory' do
    expect(project.run_task('input').lines(chomp: true)).to eq(['""', '["input"]', File.realpath(project.checkout)])
  end

  it 'does not hide a missing require' do
    expect { project.run_task('undeclared') }.to raise_error(RuntimeError, /uninitialized constant.*Find/)
  end

  it 'starts a new process when a variable that Ruby reads at startup changes' do
    project.environment['LANG'] = 'en_US.UTF-8'
    original = parent
    expect(project.run_task('encoding')).to eq("UTF-8\n")
    project.environment['LANG'] = 'C'
    expect(project.run_task('encoding')).to eq("US-ASCII\n")
    expect(parent).not_to eq(original)
  end

  it 'starts a new process when the bundle changes' do
    Dir.mktmpdir do |directory|
      gemfile = with_gemfile(directory, "source 'https://rubygems.org'\ngem 'rake'\n")
      project.run_task('processes')
      original = parent
      expect(parent).to eq(original)
      File.write(gemfile, "# Changed.\n#{File.read(gemfile)}")
      expect(parent).not_to eq(original)
    end
  end

  it 'loads the files of a bundle inside the project again for each task' do
    project.write('version.rb', "VERSION = '1.0.0'\n")
    with_gemfile(project.checkout, "require_relative 'version'\nsource 'https://rubygems.org'\ngem 'rake'\n")
    project.write('Rakefile', "require_relative 'version'\ntask(:version) { puts VERSION }\n")
    expect(project.run_task('version')).to eq("1.0.0\n")
    project.write('version.rb', "VERSION = '1.0.1'\n")
    expect(project.run_task('version')).to eq("1.0.1\n")
  end

  it 'reports a bundle that does not load' do
    Dir.mktmpdir do |directory|
      with_gemfile(directory, "raise 'Broken bundle.'\n")
      expect { project.run_task('streams') }.to raise_error(RuntimeError, /Broken bundle\./)
    end
  end

  it 'fails the task when the Rake process dies, and starts another for the next one' do
    original = parent
    expect { project.run_task('kill_parent') }.to raise_error(RuntimeError)
    expect(parent).not_to eq(original)
  end

  it 'runs the task when the Rake process died before it' do
    Process.kill(:KILL, parent)
    sleep 0.2
    expect(project.run_task('streams')).to eq("To output.\n")
  end

  it 'keeps the results of overlapping calls apart' do
    project.write('Rakefile', "%w[a b c d].each { |name| task(name) { puts name } }\n")
    expect(%w[a b c d].map { |name| Thread.new { project.run_task(name) } }.map(&:value)).to eq(%W[a\n b\n c\n d\n])
  end

  it 'passes a value that was changed in place' do
    project.environment.update('CHANGED' => +'before', 'LANG' => +'en_US.UTF-8')
    project.run_task('variables')
    project.environment['CHANGED'].replace('after')
    project.environment['LANG'].replace('C')
    expect(project.run_task('variables')).to include('"after"')
    expect(project.run_task('encoding')).to eq("US-ASCII\n")
  end

  it 'accepts a relative directory' do
    Dir.chdir(project.directory) do
      expect(project.run_task('input', chdir: 'checkout')).to include(File.realpath(project.checkout))
    end
  end

  it 'loads the files that RUBYOPT names again for each task' do
    preloaded = File.join(project.directory, 'preloaded.rb')
    project.environment['RUBYOPT'] = "-r#{preloaded}"
    project.write('Rakefile', 'task(:value) { puts VALUE }')
    %w[1 2].each do |value|
      File.write(preloaded, "VALUE = #{value}\n")
      expect(project.run_task('value')).to eq("#{value}\n")
    end
  end

  it 'does not take a late answer for the answer to the next task' do
    project.run_task('streams')
    expect { Timeout.timeout(0.5) { project.run_task('slow') } }.to raise_error(Timeout::Error)
    expect { project.run_task('reject') }.to raise_error(RuntimeError, /Rejected\./)
  end

  it 'starts a Rake process for each task where Ruby cannot fork' do
    allow(Process).to receive(:respond_to?).and_call_original
    allow(Process).to receive(:respond_to?).with(:fork).and_return(false)
    expect(project.run_task('streams')).to eq("To output.\n")
    expect(Array.new(2) { parent }).to eq([Process.pid] * 2)
    expect { project.run_task('reject') }.to raise_error(RuntimeError, /\ATo output\..*Rejected\./m)
  end

  it 'ends the Rake process with the project' do
    pid = nil
    with_release_project do |other|
      other.write('Rakefile', 'task(:parent) { puts Process.ppid }')
      pid = other.run_task('parent').to_i
      expect(Process.kill(0, pid)).to eq(1)
    end
    expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
  end
end
