# frozen_string_literal: true

require "rails_helper"

RSpec.shared_context "URL upload mutation" do
  include_context "mock URL downloads"

  let(:url) { "https://files.example.test/report" }
  let(:query) do
    <<~GRAPHQL
      mutation($url: String!) {
        createUrlUpload(input: {url: $url}) { directUpload { signedBlobId serviceUrl } }
      }
    GRAPHQL
  end

  before do
    allow(Resolv).to receive(:getaddresses).with("files.example.test").and_return(["93.184.216.34"])
  end

  def expect_unauthorized_upload
    expect(Resolv).not_to receive(:getaddresses)
    expect { graphql_raw_post(raw: query, variables: { url: url }) }.not_to change(ActiveStorage::Blob, :count)
    expect(graphql_response.errors.first.message).to eq("Upload not authorized")
  end
end

RSpec.describe GraphqlController, type: :controller do
  include_context "URL upload mutation"

  it "rejects an anonymous upload before resolving the URL" do
    expect_unauthorized_upload
  end

  it "rejects a locked agent before resolving the URL" do
    allow(controller).to receive(:current_user).and_return(Agent.new(locked_at: Time.current))
    expect_unauthorized_upload
  end

  context "with messenger headers" do
    let(:app) { FactoryBot.create(:app) }
    let(:visitor) { app.add_anonymous_user({}) }

    before do
      request.headers.merge!("APP" => app.key, "SESSION-ID" => visitor.session_id, "Origin" => app.domain_url)
    end

    it "rejects an unknown session before DNS" do
      request.headers["SESSION-ID"] = "unknown"
      expect_unauthorized_upload
    end

    it "rejects a blocked visitor before DNS" do
      visitor.block!
      expect_unauthorized_upload
    end

    it "rejects an unapproved origin before DNS" do
      request.headers["Origin"] = "https://other.example.test"
      expect_unauthorized_upload
    end
  end

  context "with an authenticated agent" do
    let(:internal_url) { "http://private.example.test/report" }

    before do
      app = FactoryBot.create(:app)
      sign_in app.add_agent({ email: "uploader@example.com" }).agent
      allow(Resolv).to receive(:getaddresses).with("private.example.test").and_return(["fd00::2"])
    end

    it "stores the file from a public redirect and returns its download link" do
      final_url = "http://cdn.example.test/final"
      allow(Resolv).to receive(:getaddresses).with("cdn.example.test").and_return(["93.184.216.35"])
      stub_request(:get, url).to_return(status: 302, headers: { "Location" => final_url })
      stub_request(:get, final_url).to_return(body: "public file")

      expect { graphql_raw_post(raw: query, variables: { url: url }) }.to change(ActiveStorage::Blob, :count).by(1)
      expect(graphql_response.errors).to be_nil
      upload = graphql_response.data.createUrlUpload.directUpload
      blob = ActiveStorage::Blob.find_signed!(upload.signedBlobId)
      expect(blob.download).to eq("public file")
      expect(upload.serviceUrl).to eq(Rails.application.routes.url_helpers.rails_blob_path(blob))
    end

    it "rejects a private destination without creating a blob" do
      expect { graphql_raw_post(raw: query, variables: { url: internal_url }) }.not_to change(ActiveStorage::Blob, :count)
      expect(graphql_response.errors.first.message).to include("public HTTP(S)")
      expect(WebMock).not_to have_requested(:any, internal_url)
    end

    it "rejects a public redirect to a private destination without storing its body" do
      stub_request(:get, url).to_return(status: 307, headers: { "Location" => internal_url })
      expect { graphql_raw_post(raw: query, variables: { url: url }) }.not_to change(ActiveStorage::Blob, :count)
      expect(graphql_response.errors.first.message).to include("public HTTP(S)")
      expect(WebMock).not_to have_requested(:any, internal_url)
    end

    it "does not store an unsuccessful response" do
      stub_request(:get, url).to_return(status: 404, body: "error")
      expect { graphql_raw_post(raw: query, variables: { url: url }) }.not_to change(ActiveStorage::Blob, :count)
      expect(graphql_response.errors.first.message).to eq("Download failed")
    end
  end
end

RSpec.describe Api::GraphqlController, type: :controller do
  include_context "URL upload mutation"

  let(:app) { FactoryBot.create(:app) }

  before do
    request.headers.merge!("APP" => app.key, "Origin" => app.domain_url)
  end

  it "rejects an app key without a messenger session before DNS" do
    expect_unauthorized_upload
  end

  it "lets a visitor upload a public URL with their existing messenger session" do
    request.headers["SESSION-ID"] = app.add_anonymous_user({}).session_id
    stub_request(:get, url).to_return(body: "visitor file")

    graphql_raw_post(raw: query, variables: { url: url })
    expect(graphql_response.errors).to be_nil
    upload = graphql_response.data.createUrlUpload.directUpload
    expect(ActiveStorage::Blob.find_signed!(upload.signedBlobId).download).to eq("visitor file")
  end
end
