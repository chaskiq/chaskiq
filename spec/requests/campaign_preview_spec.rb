# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Campaign previews", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:tenant) { FactoryBot.create(:app) }
  let(:admin) { tenant.add_agent({ email: "admin@example.com" }, role_attrs: { role: "admin" }).agent }
  let(:template) { "Draft for {{name}} {{email}} {{custom_tag}}" }
  let(:serialized) do
    paragraph = { type: "paragraph", content: [{ type: "text", text: template }] }
    { type: "doc", content: [paragraph] }.to_json
  end
  let(:campaign) do
    FactoryBot.create(:campaign, app: tenant, state: "disabled", html_content: "<p>Draft HTML</p>",
                                 serialized_content: serialized)
  end
  let(:path) { "/apps/#{tenant.key}/premailer/#{campaign.id}" }

  it "rejects anonymous requests for both versions of a draft" do
    [{}, { preview: true }].each do |params|
      get path, params: params
      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to be_empty
    end
  end

  it "denies an agent without campaign read access" do
    sign_in tenant.add_agent({ email: "agent@example.com" }, role_attrs: { role: "agent" }).agent
    get path, params: { preview: true }
    expect(response).to have_http_status(:forbidden)
  end

  it "denies an administrator of another app" do
    other = FactoryBot.create(:app)
    sign_in other.add_agent({ email: "other@example.com" }, role_attrs: { role: "admin" }).agent
    get path
    expect(response).to have_http_status(:forbidden)
  end

  it "only looks up campaigns in the authorized app" do
    sign_in admin
    other_campaign = FactoryBot.create(:campaign, app: FactoryBot.create(:app))
    get "/apps/#{tenant.key}/premailer/#{other_campaign.id}"
    expect(response).to have_http_status(:not_found)
  end

  it "returns a non-cacheable HTML draft to an authorized agent" do
    sign_in admin
    get path
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Content-Security-Policy"]).to include("sandbox")
    expect(response.body).to include("<p>Draft HTML</p>")
  end

  it "denies an agent whose account has been locked" do
    sign_in admin
    get path
    expect(response).to have_http_status(:ok)
    admin.update!(locked_at: Time.current)
    get path
    expect(response).to have_http_status(:found)
    expect(URI.parse(response.location).path).to eq(new_agent_session_path)
    expect(response.body).not_to include("Draft HTML")
  end

  it "uses sample values for HTML-only drafts and removes unsafe markup" do
    campaign.update!(serialized_content: nil, html_content: "<p>Hello {{email}}</p><script>invalid()</script>")
    sign_in admin
    get path, params: { preview: true }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("<p>Hello alex@example.com</p>")
    expect(response.body).not_to include("<script>")
  end

  it "accepts the agent session set by the editor's authenticated GraphQL request" do
    token = Doorkeeper::AccessToken.create!(resource_owner_id: admin.id, expires_in: 1.hour)
    post "/graphql", params: { query: "{ apps { key } }" }, headers: { "Authorization" => "Bearer #{token.token}" }, as: :json
    expect(response.parsed_body.dig("data", "apps")).to include("key" => tenant.key)

    get path, params: { preview: true }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Draft for Alex Example alex@example.com")
  end

  it "uses sample values even when an eligible subscriber exists" do
    contact = tenant.add_user(email: "contact@example.com", properties: { name: "Private Contact" })
    contact.update!(properties: contact.properties.merge("custom_tag" => "Private Tag"))
    expect(campaign.available_segments).to include(contact)
    sign_in admin
    get path, params: { preview: true }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Draft for Alex Example alex@example.com")
    expect(response.body).not_to include(contact.email)
    expect(response.body).not_to include("Private Contact")
    expect(response.body).not_to include("Private Tag")
  end

  it "renders a personalized preview without any subscribers" do
    sign_in admin
    get path, params: { preview: true }
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Draft for Alex Example alex@example.com")
  end
end
