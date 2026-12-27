# frozen_string_literal: true

require "rails_helper"

RSpec.describe AppPolicy do
  let(:owner) { Agent.create!(email: "owner@example.com", password: "password") }
  let(:app) { FactoryBot.create(:app, owner: owner) }
  let(:role) { app.add_agent({ email: "member@example.com" }, role_attrs: { role: "agent", access_list: ["manage"] }) }

  it "keeps the owner's permissions and the agent's read-only segment access" do
    expect(described_class.new(app, user: owner).can_manage_segments?).to be(true)
    policy = described_class.new(app, user: role.agent)
    expect(policy.can_read_segments?).to be(true)
    expect(policy.can_manage_segments?).to be_falsey
  end

  it "denies an agent without a role in the app" do
    outsider = Agent.create!(email: "outsider@example.com", password: "password")
    expect(described_class.new(app, user: outsider).can_read_segments?).to be(false)
  end

  it "denies a contact with the owner's id" do
    contact = app.app_users.build(id: owner.id)
    policy = described_class.new(app, user: contact)

    expect(policy.show?).to be(false)
    expect(policy.invite_user?).to be(false)
    expect(policy.manage?).to be(false)
    expect(policy.can_read_segments?).to be(false)
    expect(policy.can_manage_team?).to be(false)
  end

  it "denies a contact with a member's id for app, child record and context lookups" do
    contact = app.app_users.build(id: role.agent_id)
    policy = described_class.new(app, user: contact)

    expect(policy.show?).to be(false)
    expect(policy.invite_user?).to be(false)
    expect(policy.manage?).to be(false)
    expect(policy.can_read_segments?).to be(false)
    expect(described_class.new(app.segments.new, user: contact).can_read_segments?).to be(false)
    expect(described_class.new(role.agent, app: app, user: contact).can_read_segments?).to be(false)
  end

  it "ignores preloaded agent privileges for contacts" do
    contact = app.app_users.build(id: role.agent_id)
    policy = described_class.new(role.agent, user: contact, app: app, role: role, owner: true)

    expect(policy.can_manage_segments?).to be(false)
    expect(policy.update_agent?).to be(false)
    expect(policy.update_agent_role?).to be(false)
    expect(policy.destroy_agent_role?).to be(false)
  end
end
