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

  it 'raises with the error when a download fails' do
    allow(Open3).to receive(:capture3).and_return(['', 'gh: Not Found (HTTP 404)', instance_double(Process::Status, success?: false)])
    expect { described_class.new.download('releases/assets/1') }.to raise_error(RuntimeError, 'GitHub download failed: gh: Not Found (HTTP 404)')
  end
end
