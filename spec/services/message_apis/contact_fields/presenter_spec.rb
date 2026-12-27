# frozen_string_literal: true

require "rails_helper"

RSpec.describe MessageApis::ContactFields::Presenter do
  let!(:package) { AppPackage.create!(name: "ContactFields") }
  let(:app) { FactoryBot.create(:app) }
  let(:integration) { app.find_app_package(package.name) }
  let(:admin) { app.add_agent({ email: "admin@example.com" }, role_attrs: { role: "admin" }).agent }
  let(:contact) { app.add_user(email: "contact@example.com") }
  let(:other_app) { FactoryBot.create(:app) }
  let(:other_contact) { other_app.add_user(email: "other@example.com") }
  let(:conversation) { app.conversations.create!(main_participant: contact) }

  def expect_denied(actor, **identifiers)
    ctx = identifiers.merge(package: integration, current_user: actor,
                            field: { "id" => "submit" }, values: ActionController::Parameters.new(first_name: "Changed"))
    expect(described_class.content_hook(kind: "content", ctx: ctx)).to eq(definitions: [])
    expect(described_class.submit_hook(kind: "submit", ctx: ctx)).to eq(definitions: [])
    expect(contact.reload.first_name).not_to eq("Changed")
  end

  it "requires an agent even when called outside GraphQL with a matching numeric id" do
    expect_denied(nil, conversation_participant: contact.id)
    expect_denied(app.app_users.build(id: admin.id), conversation_participant: contact.id)
  end

  it "rejects an agent from another app" do
    outsider = other_app.add_agent({ email: "outside@example.com" }, role_attrs: { role: "admin" }).agent
    expect_denied(outsider, conversation_participant: contact.id)
  end

  it "rejects a member without contact permissions" do
    restricted = app.add_agent({ email: "restricted@example.com" }, role_attrs: { role: "admin_only" }).agent
    expect_denied(restricted, conversation_key: conversation.key)
  end

  it "never falls back to a local contact for a foreign or missing conversation" do
    foreign = other_app.conversations.create!(main_participant: other_contact)
    expect_denied(admin, conversation_key: foreign.key, conversation_participant: contact.id)
    expect_denied(admin, conversation_key: "missing", conversation_participant: contact.id)
    expect(other_contact.reload.first_name).not_to eq("Changed")
  end

  it "rejects a contact outside the app even when referenced by a local conversation" do
    inconsistent = app.conversations.create!(main_participant: other_contact)
    expect_denied(admin, conversation_participant: other_contact.id)
    expect_denied(admin, conversation_key: inconsistent.key)
    expect(other_contact.reload.first_name).not_to eq("Changed")
  end

  it "rejects conflicting or malformed identifiers" do
    another = app.add_user(email: "another@example.com")
    expect_denied(admin, conversation_key: conversation.key, conversation_participant: another.id)
    expect_denied(admin, conversation_participant: [contact.id])
    expect_denied(admin, conversation_key: [conversation.key])
    expect_denied(admin)
  end

  it "accepts a local contact id or conversation key on its own" do
    ctx = { package: integration, current_user: admin }
    by_id = described_class.content_hook(kind: "content", ctx: ctx.merge(conversation_participant: contact.id))
    by_key = described_class.content_hook(kind: "content", ctx: ctx.merge(conversation_key: conversation.key))
    expect(by_id[:definitions]).to be_present
    expect(by_key).to eq(by_id)
  end
end
