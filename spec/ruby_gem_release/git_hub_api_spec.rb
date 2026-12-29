# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'ruby-gem-release/github_api'

RSpec.describe RubyGemRelease::GitHubAPI do
  it 'posts JSON parameters through gh and parses a successful response', :aggregate_failures do
    status = instance_double(Process::Status, success?: true)
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n\r\n{\"body\":\"- Change.\"}", '', status])
    expect(described_class.new(repository: 'owner/example').post('releases/generate-notes', 'tag_name' => 'v0.2.0')).to eq('body' => '- Change.')
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', '--method', 'POST', '--input', '-', 'repos/owner/example/releases/generate-notes',
                                                   stdin_data: '{"tag_name":"v0.2.0"}')
  end

  it 'raises with the HTTP status when the request fails' do
    failed = instance_double(Process::Status, success?: false)
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 403 Forbidden\n\n{\"message\":\"Forbidden\"}", 'gh: Forbidden (HTTP 403)', failed])
    expect { described_class.new.post('releases/generate-notes', {}) }.to raise_error(RuntimeError, /HTTP 403.*Forbidden/)
  end

  it 'downloads raw bytes as octet-stream by default, or with another accepted type', :aggregate_failures do
    status = instance_double(Process::Status, success?: true)
    allow(Open3).to receive(:capture3).and_return(["PK\x03\x04", '', status])
    api = described_class.new(repository: 'owner/example')
    expect(api.download('releases/assets/1')).to eq("PK\x03\x04")
    expect(api.download('actions/artifacts/7/zip', accept: 'application/vnd.github+json')).to eq("PK\x03\x04")
    expect(Open3).to have_received(:capture3).with('gh', 'api', 'repos/owner/example/releases/assets/1', '--header', 'Accept: application/octet-stream')
    expect(Open3).to have_received(:capture3).with('gh', 'api', 'repos/owner/example/actions/artifacts/7/zip', '--header', 'Accept: application/vnd.github+json')
  end

  it 'lists every page of a list endpoint', :aggregate_failures do
    status = instance_double(Process::Status, success?: true)
    pages = { 1 => (1..100).map { |id| { 'id' => id } }, 2 => [{ 'id' => 101 }] }
    allow(Open3).to receive(:capture3) do |*arguments|
      page = Integer(arguments.last[/page=(\d+)\z/, 1], 10)
      ["HTTP/2.0 200 OK\r\n\r\n#{JSON.generate(pages.fetch(page))}", '', status]
    end
    expect(described_class.new(repository: 'owner/example').list('releases').map { |item| item['id'] }).to eq((1..101).to_a)
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', 'repos/owner/example/releases?per_page=100&page=2')
    expect(described_class.new(repository: 'owner/example').list('releases?type=x').size).to eq(101)
    pages[2] = []
    expect(described_class.new(repository: 'owner/example').list('releases').size).to eq(100)
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', 'repos/owner/example/releases?type=x&per_page=100&page=1')
  end

  it 'asks for a version of the API', :aggregate_failures do
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 200 OK\r\n\r\n[]", '', instance_double(Process::Status, success?: true)])
    expect(described_class.new(repository: 'owner/example').list('pulls', version: '2022-11-28')).to eq([])
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', 'repos/owner/example/pulls?per_page=100&page=1', '--header', 'X-GitHub-Api-Version: 2022-11-28')
  end

  it 'deletes a resource, treating one that is already gone as deleted, and raises on other failures', :aggregate_failures do
    api = described_class.new(repository: 'owner/example')
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 204 No Content\r\n\r\n", '', instance_double(Process::Status, success?: true)])
    expect(api.delete('releases/7')).to eq(:deleted)
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', '--method', 'DELETE', 'repos/owner/example/releases/7')
    [['404', 'Not Found'], ['422', 'Reference does not exist']].each do |code, message|
      allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 #{code}\r\n\r\n{\"message\":\"#{message}\"}", "gh: #{message} (HTTP #{code})", instance_double(Process::Status, success?: false)])
      expect(api.delete('git/refs/tags/v1.2.3-next.1')).to eq(:missing)
    end
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 422\r\n\r\n{\"message\":\"Repository rule violations found\"}", 'gh: Repository rule violations found (HTTP 422)',
                                                   instance_double(Process::Status, success?: false)])
    expect { api.delete('git/refs/tags/v1.2.3-next.1') }.to raise_error(RuntimeError, /HTTP 422.*Repository rule violations found/)
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 403 Forbidden\r\n\r\n{}", 'gh: Forbidden (HTTP 403)', instance_double(Process::Status, success?: false)])
    expect { api.delete('releases/7') }.to raise_error(RuntimeError, /HTTP 403.*Forbidden/)
  end

  it 'raises with the error when a download fails' do
    allow(Open3).to receive(:capture3).and_return(['', 'gh: Not Found (HTTP 404)', instance_double(Process::Status, success?: false)])
    expect { described_class.new.download('releases/assets/1') }.to raise_error(RuntimeError, 'GitHub download failed: gh: Not Found (HTTP 404)')
  end

  it 'looks up the status and the body of any answer, but not of a failed connection', :aggregate_failures do
    failed = instance_double(Process::Status, success?: false)
    api = described_class.new(repository: 'owner/example')
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 404 Not Found\r\n\r\n{\"message\":\"Branch not protected\"}", 'gh: Branch not protected (HTTP 404)', failed])
    expect(api.lookup('branches/main/protection')).to eq(['404', { 'message' => 'Branch not protected' }])
    allow(Open3).to receive(:capture3).and_return(['', 'error connecting to api.github.com', failed])
    expect { api.lookup('branches/main/protection') }.to raise_error(RuntimeError, /error connecting/)
  end

  it 'reads the repository itself with an empty path' do
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 200 OK\r\n\r\n{\"default_branch\":\"main\"}", '', instance_double(Process::Status, success?: true)])
    described_class.new(repository: 'owner/example').get('')
    expect(Open3).to have_received(:capture3).with('gh', 'api', '--include', 'repos/owner/example')
  end

  it 'accepts the status of a created resource' do
    allow(Open3).to receive(:capture3).and_return(["HTTP/2.0 201 Created\n\n{\"number\":7}", '', instance_double(Process::Status, success?: true)])
    expect(described_class.new.post('pulls', {})).to eq('number' => 7)
  end
end
