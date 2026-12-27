# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::GraphqlController, type: :controller do
  let!(:package) { AppPackage.create!(name: "ContactFields") }
  let(:app) { FactoryBot.create(:app, encryption_key: "0123456789abcdef") }
  let(:contact) { app.add_user(email: "contact@example.com") }

  before do
    request.headers.merge!("HTTP_APP" => app.key, "HTTP_ORIGIN" => app.domain_url)
    expect(app.app_packages).to include(package)
  end

  def messenger_package(name, kind, ctx)
    graphql_raw_post(
      raw: <<~GRAPHQL,
        query($name: String!, $kind: String!, $ctx: Any!) {
          messenger { app { appPackage(id: $name) { callHook(kind: $kind, ctx: $ctx) } } }
        }
      GRAPHQL
      variables: { name: name, kind: kind, ctx: ctx }
    )
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["errors"]).to be_nil
    response.parsed_body.fetch("data").fetch("messenger").fetch("app").fetch("appPackage")
  end

  it "hides the inbox package without a messenger session" do
    expect(messenger_package(package.name, "content", conversation_participant: contact.id)).to be_nil
  end

  it "prevents a sessionless update and ignores a caller-supplied identity" do
    admin = app.add_agent({ email: "admin@example.com" }, role_attrs: { role: "admin" })
    ctx = {
      current_user: { id: admin.agent_id, kind: "Agent" },
      conversation_participant: contact.id,
      field: { id: "submit" },
      values: { email: "changed@example.com" }
    }
    expect(messenger_package(package.name, "submit", ctx)).to be_nil
    expect(contact.reload.email).to eq("contact@example.com")
  end

  it "hides the inbox package from visitors with a session" do
    visitor = app.add_anonymous_user({})
    request.headers["HTTP_SESSION_ID"] = visitor.session_id
    expect(messenger_package(package.name, "content", conversation_participant: contact.id)).to be_nil
  end

  it "prevents a signed contact from editing even their own identity through the inbox package" do
    request.headers["HTTP_ENC_DATA"] = JWE.encrypt({ email: contact.email }.to_json, app.encryption_key, alg: "dir")
    ctx = { conversation_participant: contact.id, field: { id: "submit" }, values: { email: "changed@example.com" } }
    expect(messenger_package(package.name, "submit", ctx)).to be_nil
    expect(contact.reload.email).to eq("contact@example.com")
  end

  it "keeps messenger packages available" do
    app.app_packages << AppPackage.create!(name: "ArticleSearch")
    result = messenger_package("ArticleSearch", "initialize", {})
    expect(result.dig("callHook", "definitions")).to be_present
  end
end

RSpec.describe GraphqlController, type: :controller do
  let!(:package) { AppPackage.create!(name: "ContactFields") }
  let(:app) { FactoryBot.create(:app) }
  let(:contact) { app.add_user(email: "contact@example.com") }
  let(:conversation) { app.conversations.create!(main_participant: contact) }
  let(:role) { "agent" }
  let(:agent) { app.add_agent({ email: "agent@example.com" }, role_attrs: { role: role }).agent }

  before { allow(controller).to receive(:current_resource_owner).and_return(agent) }

  def inbox_fields(kind, **options)
    ctx = { conversation_key: conversation.key, conversation_participant: contact.id.to_s }.merge(options)
    graphql_raw_post(
      raw: <<~GRAPHQL,
        query($key: String!, $name: String!, $kind: String!, $ctx: Any!) {
          app(key: $key) { appPackage(id: $name) { callHook(kind: $kind, ctx: $ctx) } }
        }
      GRAPHQL
      variables: { key: app.key, name: package.name, kind: kind, ctx: ctx }
    )
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body["errors"]).to be_nil
    response.parsed_body.dig("data", "app", "appPackage", "callHook", "definitions")
  end

  it "shows the contact without an edit button to a read-only agent" do
    fields = inbox_fields("content")
    expect(fields.find { |item| item["type"] == "data-table" }["items"].pluck("value")).to include(contact.email)
    expect(fields.pluck("type")).not_to include("button")
  end

  it "rejects updates by a read-only agent" do
    fields = inbox_fields("submit", field: { id: "submit" }, values: { email: "changed@example.com" })
    expect(fields).to eq([])
    expect(contact.reload.email).to eq("contact@example.com")
  end

  context "with contact management access" do
    let(:role) { "admin" }

    it "can open the editor and update permitted fields on the conversation participant" do
      expect(inbox_fields("content").pluck("type")).to include("button")
      expect(inbox_fields("submit", field: { id: "fullcontact-enrich-btn" }).pluck("type")).to include("input")
      values = { first_name: "Alex", email: "edited@example.com", app_id: 0 }
      inbox_fields("submit", field: { id: "submit" }, values: values)
      expect(contact.reload).to have_attributes(first_name: "Alex", email: "edited@example.com", app_id: app.id)
    end
  end
end
