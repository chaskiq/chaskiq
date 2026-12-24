# frozen_string_literal: true

RSpec.shared_context "mock URL downloads" do
  require "webmock/rspec/matchers"
  include WebMock::API
  include WebMock::Matchers

  around do |example|
    WebMock.enable!
    example.run
  ensure
    WebMock.reset!
    WebMock.disable!
  end
end
