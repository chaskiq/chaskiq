# frozen_string_literal: true

require "net/http"
require "resolv"

class PublicUrlFetcher
  class Error < StandardError; end

  MAX_REDIRECTS = 5
  REDIRECT_CODES = %w[301 302 303 307 308].freeze
  INVALID_URL = "A public HTTP(S) URL is required"

  def self.get(url, &)
    request(url, Net::HTTP::Get, redirects: MAX_REDIRECTS, &)
  end

  # The widget payload belongs only to the registered integration endpoint.
  def self.post_json(url, payload)
    request(url, Net::HTTP::Post, redirects: 0, body: payload.to_json, &:body)
  end

  def self.request(url, request_class, redirects:, body: nil)
    uri = URI.parse(url.to_s)
    (redirects + 1).times do |hop|
      http = connection(uri)
      request = request_class.new(uri, "User-Agent" => "ChaskiqApp/Crawler")
      if body
        request["Content-Type"] = "application/json"
        request.body = body
      end
      http.request(request) do |response|
        return yield(response) if response.is_a?(Net::HTTPSuccess)

        raise Error, "Download failed" unless REDIRECT_CODES.include?(response.code)
        raise Error, "Too many redirects" if hop == redirects
        raise Error, "Invalid redirect" if response["Location"].blank?

        uri = uri.merge(response["Location"])
        break
      end
    end
  rescue URI::Error, SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError,
         Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error
    raise Error, "Download failed"
  end
  private_class_method :request

  def self.connection(uri)
    ip = public_address!(uri)
    # Keep the hostname for Host, SNI and TLS verification. Connect directly
    # to the validated IP on every hop, without proxies or a second DNS lookup.
    http = Net::HTTP.new(uri.hostname, uri.port, nil)
    http.ipaddr = ip
    http.use_ssl = uri.is_a?(URI::HTTPS)
    http.verify_mode = OpenSSL::SSL::VERIFY_PEER if http.use_ssl?
    http.open_timeout = http.read_timeout = http.write_timeout = 10
    http.max_retries = 0
    http.ignore_eof = false
    http
  end
  private_class_method :connection

  def self.public_address!(uri)
    raise Error, INVALID_URL unless uri.is_a?(URI::HTTP) && uri.hostname.present?
    raise Error, INVALID_URL unless uri.userinfo.nil? && uri.port.between?(1, 65_535)

    addresses = Resolv.getaddresses(uri.hostname)
    raise Error, INVALID_URL unless addresses.any? && addresses.all? { |address| PublicIpAddress.public?(address) }

    addresses.first
  rescue Resolv::ResolvError, IPAddr::InvalidAddressError
    raise Error, INVALID_URL
  end
  private_class_method :public_address!
end
