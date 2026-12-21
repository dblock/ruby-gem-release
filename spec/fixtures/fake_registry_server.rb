# frozen_string_literal: true

require 'digest'
require 'json'
require 'socket'
require 'uri'

# An OCI registry on a loopback port, so that no spec contacts a real registry.
class FakeRegistryServer
  Request = Data.define(:verb, :path, :query, :headers, :body)

  # challenge is :bearer, :basic, or nil. The other options make the server misbehave.
  attr_accessor :challenge, :token, :paginate, :fail_tags, :foreign_location, :wrong_digest, :location_query, :token_body, :redirect, :realm, :link
  attr_reader :requests, :blobs, :manifests

  def initialize(challenge: :bearer)
    @challenge = challenge
    @token = 'registry-token'
    @requests = []
    @blobs = {}
    @manifests = {}
    @server = TCPServer.new('127.0.0.1', 0)
    @thread = Thread.new { serve }
  end

  def origin
    "http://127.0.0.1:#{@server.addr[1]}"
  end

  def writes
    requests.select { |request| %w[POST PUT].include?(request.verb) }
  end

  def close
    @server.close
    @thread.join
  end

  private

  def serve
    loop do
      socket = @server.accept
      respond(socket)
      socket.close
    end
  rescue IOError
    nil
  end

  def respond(socket)
    request = read(socket) or return
    requests << request
    status, headers, body = route(request)
    headers = headers.merge('content-length' => body.bytesize, 'connection' => 'close')
    socket.write("HTTP/1.1 #{status} Status\r\n#{headers.map { |name, value| "#{name}: #{value}\r\n" }.join}\r\n")
    socket.write(body) unless request.verb == 'HEAD'
  end

  def read(socket)
    verb, target, = socket.gets&.split
    return unless target

    headers = read_headers(socket)
    path, query = target.split('?', 2)
    Request.new(verb: verb, path: path, query: URI.decode_www_form(query.to_s).to_h, headers: headers, body: socket.read(headers.fetch('content-length', 0).to_i))
  end

  def read_headers(socket)
    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(':', 2)
      headers[name.downcase] = value.strip
    end
    headers
  end

  def route(request)
    return issue_token if request.path == '/token'
    return [401, challenge_header, ''] unless authorized?(request)
    return [307, { 'location' => "#{origin}/elsewhere" }, ''] if redirect

    repository_route(request)
  end

  def repository_route(request)
    case request.path
    when %r{/tags/list\z} then tag_list(request)
    when %r{/blobs/uploads/} then upload(request)
    when %r{/blobs/(.+)\z} then [blobs.key?(Regexp.last_match(1)) ? 200 : 404, {}, '']
    when %r{/manifests/(.+)\z} then manifest(request, Regexp.last_match(1))
    else [404, {}, '']
    end
  end

  def issue_token
    [200, {}, token_body || JSON.generate('token' => token)]
  end

  def authorized?(request)
    expected = { bearer: "Bearer #{token}", basic: "Basic #{['robot:secret'].pack('m0')}" }[challenge]
    !expected || request.headers['authorization'] == expected
  end

  def challenge_header
    return { 'www-authenticate' => 'Basic realm="registry"' } if challenge == :basic

    { 'www-authenticate' => "Bearer realm=\"#{realm || "#{origin}/token"}\",service=\"fake\"" }
  end

  def tag_list(request)
    return [500, {}, ''] if fail_tags

    tags = manifests.keys.grep_v(/\Asha256:/).sort
    return [404, {}, ''] if tags.empty?
    return [200, { 'link' => link }, JSON.generate('tags' => tags)] if link && !request.query['page']
    return [200, {}, JSON.generate('tags' => tags)] unless paginate

    tag_page(request, tags)
  end

  def tag_page(request, tags)
    page = request.query.fetch('page', '0').to_i
    headers = page + 1 < tags.size ? { 'link' => "<#{request.path}?page=#{page + 1}>; rel=\"next\"" } : {}
    [200, headers, JSON.generate('tags' => [tags[page]])]
  end

  def upload(request)
    return start_upload(request) if request.verb == 'POST'

    digest = request.query.fetch('digest')
    return [400, {}, ''] unless digest == "sha256:#{Digest::SHA256.hexdigest(request.body)}" && (!location_query || request.query['state'] == 'a b')

    blobs[digest] = request.body
    [201, {}, '']
  end

  def start_upload(request)
    location = "#{request.path}session#{'?state=a+b' if location_query}"
    location = "http://localhost:1#{location}" if foreign_location
    [202, { 'location' => location }, '']
  end

  def manifest(request, reference)
    if request.verb == 'PUT'
      digest = "sha256:#{Digest::SHA256.hexdigest(request.body)}"
      manifests[reference] = manifests[digest] = request.body
      return [201, { 'docker-content-digest' => wrong_digest ? "sha256:#{'0' * 64}" : digest }, '']
    end
    body = manifests[reference]
    body ? [200, { 'docker-content-digest' => "sha256:#{Digest::SHA256.hexdigest(body)}" }, ''] : [404, {}, '']
  end
end
