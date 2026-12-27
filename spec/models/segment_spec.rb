# frozen_string_literal: true

require "rails_helper"

RSpec.describe Segment, type: :model do
  # it{should belong_to :app}
  let!(:app) do
    FactoryBot.create :app, custom_fields: [
      { name: "custom_country", type: "string" }
    ]
  end

  describe "segment comparison safety" do
    let!(:contact) { app.add_user(email: "contact@example.com") }
    let(:email_filter) { { attribute: "email", type: "string", comparison: "eq", value: contact.email } }

    {
      "email" => "string",
      "custom_country" => "string",
      "tags" => "string",
      "last_visited_at" => "date",
      "web_sessions" => "integer"
    }.each do |attribute, type|
      it "rejects unsupported comparisons for #{attribute} even in an OR group" do
        filters = [
          { type: "match", value: "or" },
          email_filter,
          { attribute: attribute, type: type, comparison: "matches", value: "%" }
        ]
        segment = app.segments.new(predicates: filters)

        expect(segment).not_to be_valid
        expect(segment.errors[:predicates]).to be_present
        expect(segment.execute_query).to be_empty
      end
    end

    it "returns an empty page without querying Elasticsearch for unsupported comparisons" do
      segment = app.segments.new(predicates: [email_filter.merge(comparison: "unsupported")])
      expect(AppUser).not_to receive(:search)
      expect(segment.es_search(1, 20).total_count).to eq(0)
    end

    it "rejects an unsupported comparison on the match control when saving or running a segment" do
      segment = app.segments.create!(predicates: [email_filter])
      invalid = { type: "match", attribute: "match", comparison: "unsupported", value: "and" }
      expect(segment.update(predicates: [invalid, email_filter])).to be(false)
      expect(segment.execute_query).to be_empty
      expect(segment.reload.execute_query).to contain_exactly(contact)
    end

    it "keeps previously stored unsupported filters from widening a campaign audience" do
      campaign = FactoryBot.create(:campaign, app: app, segments: [email_filter])
      expect(campaign.available_segments).to contain_exactly(contact)

      campaign.update!(segments: [email_filter.merge(comparison: "matches", value: "%")])
      expect(campaign.reload.available_segments).to be_empty
    end

    it "still applies permitted comparisons to integers, strings and tags" do
      contact.update!(tag_list: ["vip"])
      app.add_user(email: "other@example.com")
      filters = [
        { type: "integer", attribute: "id", comparison: "gteq", value: contact.id },
        { type: "string", attribute: "email", comparison: "not_in", value: ["excluded@example.com"] },
        { type: "string", attribute: "tags", comparison: "contains_start", value: "vi" }
      ]
      segment = app.segments.new(predicates: filters)
      expect(segment).to be_valid
      expect(segment.execute_query).to contain_exactly(contact)
    end

    it "compares date lists against the date portion of timestamps" do
      contact.update!(last_visited_at: Time.utc(2025, 3, 12, 15))
      filter = { type: "date", attribute: "last_visited_at", comparison: "in", value: %w[2025-03-11 2025-03-12] }
      expect(app.segments.new(predicates: [filter]).execute_query).to contain_exactly(contact)
      expect(app.segments.new(predicates: [filter.merge(comparison: "not_in")]).execute_query).to be_empty
    end
  end

  describe "creation" do
    let(:predicates) do
      [{
        type: "role",
        attribute: "role",
        comparison: "eq",
        value: "user_role"
      }]
    end

    let(:predicates2) do
      [{
        type: "role",
        attribute: "role",
        comparison: "eq",
        value: "user_role"
      },
       {
         type: "last_seen",
         attribute: "role",
         comparison: "eq",
         value: "user_role"
       }]
    end

    it "add predicate" do
      segment = app.segments.create(predicates: predicates)
      expect(segment.predicates.size).to be == 1
    end

    it "add 2 predicates" do
      segment = app.segments.create(predicates: predicates2)
      expect(segment.predicates.size).to be == 2
    end

    describe "queries from predicates" do
      before :each do
        app.add_visit(email: "foo@bar.cl",
                      properties: { custom_country: "albania" })

        app.segments.create
      end

      let(:predicates) do
        [{ attribute: "last_visited_at",
           comparison: "gteq",
           type: "date",
           value: "1 days ago" }.with_indifferent_access]
      end

      let(:predicates_for_empty) do
        [{ attribute: "last_visited_at",
           comparison: "lteq",
           type: "date",
           value: "1 days ago" }.with_indifferent_access]
      end

      let(:online_predicate) do
        { attribute: "state",
          comparison: "eq",
          type: "string",
          value: "online" }.with_indifferent_access
      end

      let(:email_predicate) do
        [{ attribute: "email",
           comparison: "eq",
           type: "string",
           value: "foo@bar.cl" }.with_indifferent_access]
      end

      let(:not_email_predicate) do
        [{ attribute: "email",
           comparison: "not_eq",
           type: "string",
           value: "foo@bar.cl" }.with_indifferent_access]
      end

      let(:predicates_with_or) do
        predicates << online_predicate
        predicates << {
          attribute: "match",
          comparison: "match",
          value: "or",
          type: "match"
        }.with_indifferent_access
      end

      let(:predicates_with_and) do
        predicates << online_predicate
      end

      let(:predicates_on_jsonb) do
        [{ attribute: "custom_country",
           comparison: "eq",
           type: "string",
           value: "albania" }.with_indifferent_access]
      end

      it "with date predicate gteq" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates)
        expect(app.segments.first.execute_query.count).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates
        )

        expect(comparator.compare).to be_truthy
      end

      it "with date predicate lteq" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_for_empty)
        expect(app.segments.first.execute_query.count).to be == 0

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_for_empty
        )

        expect(comparator.compare).to be_falsey
      end

      it "with multiple predicates concat or" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_with_or)
        expect(app.segments.first.execute_query.count).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_with_or
        )

        expect(comparator.compare).to be_truthy
      end

      it "with multiple predicates concat and" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_with_and)
        expect(app.segments.first.execute_query.count).to be == 0

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_with_and
        )

        expect(comparator.compare).to be_falsey
      end

      it "with jsonb" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_on_jsonb)
        expect(app.segments.first.execute_query.count).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_jsonb
        )

        expect(comparator.compare).to be_truthy
      end

      it "with user attribute" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(email_predicate)

        expect(app.segments.first.execute_query.count).to be == 1
        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: email_predicate
        )

        expect(comparator.compare).to be_truthy
      end

      it "with user attribute" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(not_email_predicate)
        expect(app.segments.first.execute_query.count).to be == 0
        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: not_email_predicate
        )

        expect(comparator.compare).to be_falsey
      end

      let(:predicates_on_tags) do
        [{ attribute: "tags",
           comparison: "eq",
           type: "string",
           value: "foo" }.with_indifferent_access]
      end

      let(:predicates_on_tags_contains_multiple) do
        [
          {
            type: "match",
            value: "or"
          }.with_indifferent_access,
          { attribute: "tags",
            comparison: "contains_ends",
            type: "string",
            value: "oo" }.with_indifferent_access,
          { attribute: "tags",
            comparison: "contains_ends",
            type: "string",
            value: "aa" }.with_indifferent_access
        ]
      end

      let(:predicates_on_tags_contains) do
        predicates << { attribute: "tags",
                        comparison: "contains_ends",
                        type: "string",
                        value: "oo" }.with_indifferent_access
      end

      let(:predicates_on_user_type) do
        [
          { "type" => "match", "value" => "and", "attribute" => "match", "comparison" => "and" },
          { "type" => "string", "value" => %w[AppUser Lead Visitor], "attribute" => "type", "comparison" => "in" }
        ]
      end

      it "app type in" do
        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_on_user_type)
        expect(app.segments.first.execute_query.count).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_user_type
        )

        expect(comparator.compare).to be_truthy
      end

      it "with user tag" do
        app.app_users.each { |o| o.tag_list << "foo"; o.save }

        allow_any_instance_of(Segment).to receive(:predicates).and_return(predicates_on_tags)
        expect(app.segments.first.execute_query.size).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_tags
        )

        expect(comparator.compare).to be_truthy
      end

      it "with user tag contains ends" do
        app.app_users.each { |o| o.tag_list << "foo"; o.save }

        allow_any_instance_of(Segment).to receive(:predicates).and_return(
          predicates_on_tags_contains
        )

        expect(app.segments.first.execute_query.size).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_tags_contains
        )

        expect(comparator.compare).to be_truthy
      end

      it "with user tag multiple" do
        app.app_users.each { |o| o.tag_list << "foo"; o.save }

        allow_any_instance_of(Segment).to receive(:predicates).and_return(
          predicates_on_tags_contains_multiple
        )

        expect(app.segments.first.execute_query.size).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_tags_contains_multiple
        )

        expect(comparator.compare).to be_truthy
      end

      let(:predicates_on_tags_contains_multiple_2) do
        [
          {
            type: "match",
            value: "or"
          }.with_indifferent_access,
          { attribute: "name",
            comparison: "contains_ends",
            type: "string",
            value: "arilyn" }.with_indifferent_access,
          { attribute: "tags",
            comparison: "contains_ends",
            type: "string",
            value: "foo" }.with_indifferent_access
        ]
      end

      it "OR with user tag multiple and by name " do
        app.app_users.each { |o| o.tag_list << "foo"; o.save }

        app.app_users.first.update(name: "marilyn")

        allow_any_instance_of(Segment).to receive(:predicates).and_return(
          predicates_on_tags_contains_multiple_2
        )

        expect(app.segments.first.execute_query.size).to be == 1

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates_on_tags_contains_multiple_2
        )

        expect(comparator.compare).to be_truthy
      end

      it "AND with user tag multiple with exclude" do
        predicates = predicates_on_tags
        predicates << {
          attribute: "tags",
          comparison: "not_contains",
          type: "string",
          value: "marilyn"
        }.with_indifferent_access

        app.app_users.each { |o| o.tag_list.add("foo") }

        app.app_users.first.tag_list.add("marilyn")

        allow_any_instance_of(Segment).to receive(:predicates).and_return(
          predicates
        )

        expect(app.segments.first.execute_query.size).to be == 0

        comparator = SegmentComparator.new(
          user: app.app_users.last,
          predicates: predicates
        )

        expect(comparator.compare).to be_falsey
      end
    end
  end
end
