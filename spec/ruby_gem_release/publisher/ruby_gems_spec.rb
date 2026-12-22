# frozen_string_literal: true

require 'spec_helper'
require 'ruby-gem-release/publisher/ruby_gems'
require 'ruby-gem-release/package/ruby_gem'
require 'tmpdir'

RSpec.describe RubyGemRelease::Publisher::RubyGems do
  let(:directory) { Dir.mktmpdir }
  let(:artifacts) { File.join(directory, 'artifacts') }
  let(:package) { RubyGemRelease::Package::RubyGem.new(gemspec: 'fixture.gemspec', directory: artifacts) }
  let(:release) { RubyGemRelease::Release.new(version: '1.2.3', gemspec_version: '1.2.3', date: Date.today) }
  let(:response) { instance_double(Net::HTTPResponse, code: '404', body: '{}') }

  around do |example|
    Dir.chdir(directory) { example.run }
  ensure
    FileUtils.remove_entry(directory)
  end

  before do
    File.write('fixture.gemspec', <<~RUBY)
      Gem::Specification.new do |spec|
        spec.name = 'release-fixture'
        spec.version = '1.2.3'
        spec.summary = 'Release fixture'
        spec.authors = ['Fixture']
        spec.files = ['version.rb']
      end
    RUBY
    File.write('version.rb', "VERSION = '1.2.3'\n")
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:start).with('rubygems.org', 443, use_ssl: true, open_timeout: 10, read_timeout: 30, max_retries: 0).and_yield(http)
    allow(http).to receive(:get).with('/api/v2/rubygems/release-fixture/versions/1.2.3.json?platform=ruby').and_return(response)
  end

  it 'queries the Java platform independently from the ruby publication' do
    File.write('fixture.gemspec', File.read('fixture.gemspec').sub("spec.version = '1.2.3'", "spec.version = '1.2.3'\n  spec.platform = 'java'"))
    path = package.build!(release)
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:start).and_yield(http)
    allow(http).to receive(:get).with('/api/v2/rubygems/release-fixture/versions/1.2.3.json?platform=java').and_return(response)
    allow(response).to receive_messages(code: '200', body: JSON.generate('sha' => Digest::SHA256.file(path).hexdigest))
    expect(described_class.new.published?(release, package: package)).to be(true)
    expect(http).to have_received(:get).once
  end

  it 'publishes exactly the built archive without rebuilding or consulting an edited gemspec' do
    path = package.build!(release)
    File.write('fixture.gemspec', "raise 'must use built metadata'\n")
    status = instance_double(Process::Status, success?: true)
    allow(Open3).to receive(:capture3).with(Gem.ruby, '-S', 'gem', 'push', path).and_return(['published', '', status])
    expect(described_class.new.publish!(release, package: package)).to eq('published')
    expect(Open3).to have_received(:capture3).once
  end

  it 'checks 6 times, 5 seconds apart, by default' do
    expect(described_class.new).to have_attributes(verification_attempts: 6, verification_delay_seconds: 5)
  end

  context 'when verifying that RubyGems shows the published gem' do
    subject(:destination) { described_class.new(verification_attempts: 3, verification_delay_seconds: 2) }

    before do
      allow(Kernel).to receive(:sleep)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('GITHUB_ACTIONS').and_return(nil)
      allow(response).to receive(:body).and_return(JSON.generate('sha' => Digest::SHA256.file(package.build!(release)).hexdigest))
    end

    it 'waits between looks until the exact gem shows', :aggregate_failures do
      allow(response).to receive(:code).and_return('404', '404', '200')
      expect { destination.verify_visible!(release, package: package) }.to output("RubyGems shows version 1.2.3.\n").to_stdout
      expect(Kernel).to have_received(:sleep).with(2).twice
      expect(Net::HTTP).to have_received(:start).exactly(3).times
    end

    it 'warns without failing when the gem is still missing after the last look', :aggregate_failures do
      expect { destination.verify_visible!(release, package: package) }
        .to output("RubyGems doesn't show version 1.2.3 after 3 checks. It may still be processing; check it later instead of publishing again.\n").to_stderr
      expect(Kernel).to have_received(:sleep).with(2).twice
    end

    it 'annotates the warning on GitHub Actions' do
      allow(ENV).to receive(:[]).with('GITHUB_ACTIONS').and_return('true')
      expect { destination.verify_visible!(release, package: package) }.to output(/\A::warning::RubyGems doesn't show version 1\.2\.3/).to_stderr
    end

    it 'stops looking when the registry shows a different checksum or fails', :aggregate_failures do
      allow(response).to receive(:code).and_return('404', '503')
      expect { destination.verify_visible!(release, package: package) }.to raise_error(/HTTP 503/)
      expect(Kernel).to have_received(:sleep).once
      allow(response).to receive_messages(code: '200', body: JSON.generate('sha' => '0' * 64))
      expect { destination.verify_visible!(release, package: package) }.to raise_error(/checksum differs/)
    end
  end

  it 'rejects verification bounds outside the allowed ranges', :aggregate_failures do
    [{ verification_attempts: 0 }, { verification_attempts: 61 }, { verification_attempts: '6' }, { verification_delay_seconds: -1 }, { verification_delay_seconds: 61 }, { verification_delay_seconds: 1.5 }].each do |bounds|
      expect { described_class.new(**bounds) }.to raise_error(ArgumentError, /must be an integer from/)
    end
    expect(described_class.new(verification_attempts: 1, verification_delay_seconds: 0)).to have_attributes(verification_attempts: 1, verification_delay_seconds: 0)
  end

  it 'rejects unexpected responses rather than treating them as missing versions' do
    package.build!(release)
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    %w[301 401 429 503].each do |code|
      allow(response).to receive(:code).and_return(code)
      expect { described_class.new.publish!(release, package: package) }.to raise_error(/Cannot verify RubyGems publication.*HTTP #{code}/)
    end
    expect(Open3).not_to have_received(:capture3)
  end

  it 'stops on connection and timeout failures without retrying' do
    package.build!(release)
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    [Net::OpenTimeout, SocketError, OpenSSL::SSL::SSLError].each do |error|
      allow(Net::HTTP).to receive(:start).and_raise(error, 'unavailable')
      expect { described_class.new.publish!(release, package: package) }.to raise_error(/Cannot check RubyGems.*verify connectivity/)
    end
    expect(Net::HTTP).to have_received(:start).exactly(3).times
    expect(Open3).not_to have_received(:capture3)
  end

  it 'refuses to upload a built artifact that has already been published' do
    package.build!(release)
    allow(response).to receive(:code).and_return('200')
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    expect { described_class.new.publish!(release, package: package) }.to raise_error(/checksum differs or is unavailable/)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'does not upload again when the registry proves that the exact archive is published' do
    path = package.build!(release)
    allow(response).to receive_messages(code: '200', body: JSON.generate('sha' => Digest::SHA256.file(path).hexdigest))
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    described_class.new.publish!(release, package: package)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'refuses a different published checksum or malformed readback without uploading' do
    package.build!(release)
    allow(response).to receive(:code).and_return('200')
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    allow(response).to receive(:body).and_return(JSON.generate('sha' => '0' * 64))
    expect { described_class.new.publish!(release, package: package) }.to raise_error(/checksum differs/)
    allow(response).to receive(:body).and_return('invalid')
    expect { described_class.new.publish!(release, package: package) }.to raise_error(JSON::ParserError)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'rejects changed artifacts before invoking an uploader or registry request' do
    package.build!(release)
    File.write(File.join(artifacts, 'release.gem'), 'changed')
    allow(Open3).to receive(:capture3).and_raise('Unexpected uploader')
    expect { described_class.new.publish!(release, package: package) }.to raise_error(/artifact changed/)
    expect(Net::HTTP).not_to have_received(:start)
    expect(Open3).not_to have_received(:capture3)
  end

  it 'rejects a custom package returning an artifact for a different version' do
    path = package.build!(release)
    custom = instance_double(RubyGemRelease::Package::RubyGem, artifact: path)
    expect { described_class.new.publish!(release.with_version('2.0.0'), package: custom) }.to raise_error(/Package version does not match release/)
    expect(Net::HTTP).not_to have_received(:start)
  end

  it 'propagates an upload failure without retrying' do
    path = package.build!(release)
    status = instance_double(Process::Status, success?: false)
    allow(Open3).to receive(:capture3).with(Gem.ruby, '-S', 'gem', 'push', path).and_return(['', 'upload failed', status])
    expect { described_class.new.publish!(release, package: package) }.to raise_error(/Publisher command failed.*upload failed/)
    expect(Open3).to have_received(:capture3).once
  end

  it 'accepts a failed push only when readback proves the exact archive was published' do
    path = package.build!(release)
    allow(response).to receive(:code).and_return('404', '200')
    allow(response).to receive(:body).and_return(JSON.generate('sha' => Digest::SHA256.file(path).hexdigest))
    allow(Open3).to receive(:capture3).with(Gem.ruby, '-S', 'gem', 'push', path)
                                      .and_return(['', 'version already published', instance_double(Process::Status, success?: false)])
    expect { described_class.new.publish!(release, package: package) }.not_to raise_error
    expect(Open3).to have_received(:capture3).once
    expect(Net::HTTP).to have_received(:start).twice
  end
end
