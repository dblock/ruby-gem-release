# frozen_string_literal: true

require 'socket'

# A local HTTP server on 127.0.0.1 for download specs. Routes map a request path with its query
# to [status, headers, body]; every request's path and headers are recorded.
class LoopbackServer
  Request = Data.define(:path, :headers)

  attr_reader :requests

  def initialize(routes = {})
    @routes = routes
    @requests = Queue.new
    @server = TCPServer.new('127.0.0.1', 0)
    @thread = Thread.new { loop { serve(@server.accept) } }
  end

  def url(path = '')
    "http://127.0.0.1:#{@server.addr[1]}#{path}"
  end

  def route(path, status = 200, headers = {}, body = '')
    @routes[path] = [status, headers, body]
  end

  def recorded
    Array.new(@requests.size) { @requests.pop }
  end

  def stop
    @thread.kill
    @server.close
  end

  private

  def serve(client)
    path = client.gets.to_s.split[1]
    @requests << Request.new(path: path, headers: read_headers(client))
    status, extra, body = @routes.fetch(path, [404, {}, '{}'])
    headers = { 'Content-Length' => body.bytesize, 'Connection' => 'close' }.merge(extra).map { |key, value| "#{key}: #{value}\r\n" }.join
    client.write("HTTP/1.1 #{status} X\r\n#{headers}\r\n#{body.b}")
  ensure
    client.close
  end

  def read_headers(client)
    headers = {}
    while (line = client.gets) && line != "\r\n"
      key, value = line.chomp.split(': ', 2)
      headers[key.downcase] = value
    end
    headers
  end
end
