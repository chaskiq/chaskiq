# frozen_string_literal: true

require "ipaddr"

module PublicIpAddress
  RESERVED = %w[
    0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
    192.0.0.0/24 192.0.2.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24
    224.0.0.0/4 240.0.0.0/4 ::/96 ::ffff:0:0/96 64:ff9b::/96 100::/64 2001::/32
    2001:db8::/32 2002::/16 fc00::/7 fe80::/10 ff00::/8
  ].map { |range| IPAddr.new(range) }.freeze
  GLOBAL_IPV6 = IPAddr.new("2000::/3")
  # Azure's platform virtual IP is reachable from the VM despite its public address.
  EXCLUDED_FROM_DOWNLOADS = (RESERVED + %w[168.63.129.16 192.88.99.0/24 2001::/23 3fff::/20].map { |range| IPAddr.new(range) }).freeze

  def self.public?(address)
    ip = IPAddr.new(address)
    return false unless ip.ipv4? || GLOBAL_IPV6.include?(ip)

    EXCLUDED_FROM_DOWNLOADS.none? { |range| range.include?(ip) }
  end
end
