# frozen_string_literal: true

require "rails_helper"

RSpec.describe PublicUrlFetcher do
  include_context "mock URL downloads"

  let(:url) { "https://page.example.test/start" }

  it "connects directly to a validated IP while retaining the hostname and TLS verification" do
    allow(Resolv).to receive(:getaddresses).with("page.example.test").once.and_return(["2606:4700:4700::1111"])
    expect(Net::HTTP).to receive(:new).with("page.example.test", 443, nil).and_wrap_original do |original, *args|
      original.call(*args).tap do |http|
        expect(http).to receive(:ipaddr=).with("2606:4700:4700::1111").and_call_original
        expect(http).to receive(:use_ssl=).with(true).and_call_original
        expect(http).to receive(:verify_mode=).with(OpenSSL::SSL::VERIFY_PEER).and_call_original
      end
    end
    stub_request(:get, url).to_return(body: "public")

    expect(described_class.get(url, &:body)).to eq("public")
  end

  it "rejects private, loopback, link-local, translated, multicast, mixed and empty DNS answers before connecting" do
    results = [
      %w[0.0.0.0], %w[10.0.0.2], %w[127.0.0.1], %w[100.64.0.1], %w[169.254.1.1],
      %w[::1], %w[fd00::2], %w[fe80::1], %w[::ffff:127.0.0.1], %w[64:ff9b::1],
      %w[ff02::1], %w[93.184.216.34 192.168.1.1], []
    ]
    expect(Net::HTTP).not_to receive(:new)
    results.each do |addresses|
      allow(Resolv).to receive(:getaddresses).with("page.example.test").and_return(addresses)
      expect { described_class.get(url) }.to raise_error(described_class::Error)
    end
  end

  it "rejects unsupported schemes, credentials and malformed destinations before DNS" do
    expect(Resolv).not_to receive(:getaddresses)
    %w[file:///example ftp://page.example.test/ https://user@page.example.test/ http://page.example.test:0/ /relative ://].each do |input|
      expect { described_class.get(input) }.to raise_error(described_class::Error)
    end
  end

  it "validates DNS again for a relative redirect on the same host" do
    allow(Resolv).to receive(:getaddresses).with("page.example.test").and_return(["93.184.216.34"], ["10.1.2.3"])
    stub_request(:get, url).to_return(status: 307, headers: { "Location" => "/next" })

    expect { described_class.get(url) }.to raise_error(described_class::Error)
    expect(WebMock).not_to have_requested(:get, "https://page.example.test/next")
  end

  it "validates the scheme again on redirects" do
    allow(Resolv).to receive(:getaddresses).with("page.example.test").once.and_return(["93.184.216.34"])
    stub_request(:get, url).to_return(status: 302, headers: { "Location" => "ftp://other.example.test/file" })

    expect { described_class.get(url) }.to raise_error(described_class::Error, /public HTTP/)
  end

  it "stops circular redirects" do
    allow(Resolv).to receive(:getaddresses).with("page.example.test").and_return(["93.184.216.34"])
    stub_request(:get, url).to_return(status: 302, headers: { "Location" => "/start" })

    expect { described_class.get(url) }.to raise_error(described_class::Error, "Too many redirects")
    expect(WebMock).to have_requested(:get, url).times(described_class::MAX_REDIRECTS + 1)
  end
end
