# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Integration package iframes", type: :request do
  include_context "mock URL downloads"

  let(:tenant) { FactoryBot.create(:app) }
  let(:visitor) { tenant.add_anonymous_user({}) }
  let(:endpoint) { "https://frames.example.test/widget?view=compact" }
  let(:package) do
    AppPackage.create!(name: "ExampleFrame", sheet_url: endpoint,
                       api_url: "https://frames.example.test/api", initialize_url: "https://frames.example.test/start",
                       configure_url: "https://frames.example.test/configure", content_url: "https://frames.example.test/content")
  end
  let!(:integration) { tenant.app_package_integrations.create!(app_package: package) }
  let(:action) { { "type" => "frame", "url" => endpoint } }
  let(:frame) do
    { "app_id" => tenant.key, "id" => package.name, "session_id" => visitor.session_id,
      "field" => { "action" => action }, "values" => { "locale" => "es" } }
  end

  def open_frame
    get "/package_iframe/#{package.name.downcase}", params: { data: { data: frame }.to_json }
  end

  context "with an external integration" do
    before do
      allow(Resolv).to receive(:getaddresses).with("frames.example.test").and_return(["93.184.216.34"])
    end

    it "posts widget data to the registered sheet and renders the returned HTML in an isolated origin" do
      frame["enc_data"] = "opaque credentials"
      stub_request(:post, endpoint).with(headers: { "Content-Type" => "application/json" }) do |request|
        payload = JSON.parse(request.body)
        expect(payload.fetch("data")).to eq(frame.except("session_id", "enc_data"))
        expect(payload.fetch("user").fetch("id")).to eq(visitor.id)
        expect(payload.fetch("user")).not_to have_key("session_id")
      end.to_return(body: "<p>Registered integration</p>")

      open_frame
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<p>Registered integration</p>")
      expect(response.headers["Content-Security-Policy"]).to eq("sandbox allow-scripts allow-forms")
      expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      expect(WebMock).to have_requested(:post, endpoint).once
    end

    it "does not render a failed integration response" do
      stub_request(:post, endpoint).to_return(status: 502, body: "<p>Upstream error</p>")
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to be_empty
    end

    it "uses the configured URL even when the widget supplies no destination" do
      action.delete("url")
      stub_request(:post, endpoint).to_return(body: "<p>Registered integration</p>")
      open_frame
      expect(response).to have_http_status(:ok)
      expect(WebMock).to have_requested(:post, endpoint).once
    end

    it "rejects an override of the host, path, query or native presenter before opening any connection" do
      frame.delete("session_id")
      expect(Resolv).not_to receive(:getaddresses)
      expect(Net::HTTP).not_to receive(:new)
      ["https://other.example.test/widget", "https://frames.example.test/other",
       "https://frames.example.test/widget?view=other", "http://127.0.0.1/", "/package_iframe_internal/ExampleFrame"].each do |destination|
        action["url"] = destination
        open_frame
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    it "rejects an invalid signature instead of falling back to the widget payload" do
      expect(Net::HTTP).not_to receive(:new)
      get "/package_iframe/ExampleFrame", params: { token: "invalid", data: { data: frame }.to_json }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects a payload that names another package" do
      frame["id"] = "DifferentPackage"
      expect(Net::HTTP).not_to receive(:new)
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "requires the package to be installed in the requested app" do
      frame["app_id"] = FactoryBot.create(:app).key
      expect(Net::HTTP).not_to receive(:new)
      open_frame
      expect(response).to have_http_status(:not_found)
    end

    it "binds a conversation iframe to the package recorded on the visitor's message" do
      conversation = tenant.start_conversation(message: { html_content: "hello" }, from: visitor)
      message = conversation.add_message(from: visitor, controls: { app_package: package.name })
      frame.merge!("conversation_key" => conversation.key, "message_key" => message.key)
      stub_request(:post, endpoint).to_return(body: "<p>Conversation frame</p>")
      open_frame
      expect(response).to have_http_status(:ok)

      other = tenant.app_package_integrations.create!(app_package: AppPackage.create!(name: "UiCatalog"))
      frame["id"] = other.app_package.name
      action["url"] = "/package_iframe_internal/UiCatalog"
      expect(MessageApis::UiCatalog::Presenter).not_to receive(:sheet_view)
      get "/package_iframe/UiCatalog", params: { data: { data: frame }.to_json }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(WebMock).to have_requested(:post, endpoint).once
    end

    it "does not forward data for another visitor's message" do
      other = tenant.add_anonymous_user({})
      conversation = tenant.start_conversation(message: { html_content: "hello" }, from: other)
      message = conversation.add_message(from: other, controls: { app_package: package.name })
      frame.merge!("conversation_key" => conversation.key, "message_key" => message.key)
      expect(Net::HTTP).not_to receive(:new)
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects an integration without a registered sheet URL" do
      package.update!(sheet_url: nil)
      expect(Net::HTTP).not_to receive(:new)
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "blocks a registered URL with both public and private DNS addresses" do
      allow(Resolv).to receive(:getaddresses).with("frames.example.test").and_return(["93.184.216.34", "fd00::2"])
      expect(Net::HTTP).not_to receive(:new)
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "refuses redirects without forwarding the widget payload to a second destination" do
      ["http://127.0.0.1/resource", "https://other.example.test/resource"].each do |destination|
        stub_request(:post, endpoint).to_return(status: 307, headers: { "Location" => destination })
        open_frame
        expect(response).to have_http_status(:unprocessable_entity)
        expect(WebMock).not_to have_requested(:any, destination)
      end
    end
  end

  context "with a native integration" do
    let(:package) { AppPackage.create!(name: "UiCatalog") }
    let(:action) { { "type" => "frame", "url" => "/package_iframe_internal/UiCatalog" } }

    it "renders the installed native presenter locally using the resolved visitor" do
      expect(Net::HTTP).not_to receive(:new)
      expect(MessageApis::UiCatalog::Presenter).to receive(:sheet_view).with(
        hash_including("package" => integration, "user" => visitor, "app_key" => tenant.key)
      ).and_return("<p>Local presenter</p>")
      open_frame
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Local presenter")
    end

    it "rejects a supplied public URL for a native integration" do
      action["url"] = endpoint
      expect(Net::HTTP).not_to receive(:new)
      expect(MessageApis::UiCatalog::Presenter).not_to receive(:sheet_view)
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "accepts signed native frames with the app's public key or numeric ID" do
      allow(MessageApis::UiCatalog::Presenter).to receive(:sheet_view).and_return("<p>Signed presenter</p>")
      [tenant.key, tenant.id].each do |app_id|
        token = CHASKIQ_FRAME_VERIFIER.generate({ app_id: app_id, package_id: integration.id })
        get "/package_iframe/UiCatalog", params: { token: token }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Signed presenter")
      end
    end

    it "opens a signed widget action locally only for the installation that signed it" do
      token = CHASKIQ_FRAME_VERIFIER.generate({ app_id: tenant.key, package_id: integration.id })
      action["url"] = "/package_iframe/#{package.name}?#{URI.encode_www_form(token: token)}"
      expect(Net::HTTP).not_to receive(:new)
      expect(MessageApis::UiCatalog::Presenter).to receive(:sheet_view).once.and_return("<p>Signed action</p>")
      open_frame
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Signed action")

      other_app = FactoryBot.create(:app)
      other_app.app_package_integrations.create!(app_package: package)
      frame["app_id"] = other_app.key
      open_frame
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "rejects a signed frame for a different package route" do
      token = CHASKIQ_FRAME_VERIFIER.generate({ app_id: tenant.key, package_id: integration.id })
      expect(MessageApis::UiCatalog::Presenter).not_to receive(:sheet_view)
      get "/package_iframe/Other", params: { token: token }
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end
