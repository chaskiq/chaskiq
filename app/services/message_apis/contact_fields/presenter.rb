module MessageApis::ContactFields
  class Presenter
    # Initialize flow webhook URL
    # Sent when an app has been inserted into a conversation, message or
    # the home screen, so that you can render the app.
    def self.initialize_hook(kind:, ctx:)
      return { definitions: [] } unless agent_policy(ctx)&.can_read_users?

      block_type = ctx.dig(:values, :block_type)
      {
        # ctx: ctx,
        values: { block_type: block_type },
        definitions: [
          {
            type: "content"
          }
        ]
      }
    end

    def self.user_attrs
      items_attrs = [
        { id: "first_name", label: I18n.t("contact_fields.inbox.first_name"), call: ->(user) { user.first_name } },
        { id: "last_name", label: I18n.t("contact_fields.inbox.last_name"), call: ->(user) { user.last_name } },
        { id: "email", label: I18n.t("contact_fields.inbox.email"), call: ->(user) { user.email } },
        { id: "company_name", label: I18n.t("contact_fields.inbox.company"), call: ->(user) { user.company_name } },
        { id: "phone", label: I18n.t("contact_fields.inbox.phone"), call: ->(user) { user.phone } }
      ]
    end

    # Both opening the editor and saving it require contact management access.
    def self.submit_hook(kind:, ctx:)
      return { definitions: [] } unless agent_policy(ctx)&.can_manage_users?

      user = contact_for(ctx)
      return { definitions: [] } unless user

      error_notice = {
        type: "text",
        text: "errors updating contact information",
        style: "notice-error"
      }

      success_notice = {
        type: "text",
        text: "Fields updated successfully",
        style: "notice-success"
      }

      definitions = []

      if ctx[:field]["id"] == "submit"
        attrs = ctx[:values].permit(
          :first_name,
          :last_name,
          :company_name,
          :email,
          :phone
        )

        user.update(attrs)

        definitions << (user.errors.any? ? error_notice : success_notice)
      end

      user_attrs.each do |o|
        definitions << {
          id: o[:id],
          type: "input",
          label: o[:label],
          errors: user.errors[o[:id]].join(","),
          value: o[:call].call(user)
        }
      end

      definitions << {
        id: "submit",
        label: "Submit",
        type: "button",
        variant: "success",
        action: {
          type: "submit"
        }
      }

      {
        definitions: definitions
      }
    end

    # Configure flow webhook URL (optional)
    # Sent when a teammate wants to use your app, so that you can show
    # them configuration options before it’s inserted. Leaving this option
    # blank will skip configuration.
    def self.configure_hook(kind:, ctx:)
      return { definitions: [] } unless agent_policy(ctx)&.can_read_users?

      {
        kind: "initialize",
        definitions: []
        # results: results
      }
    end

    def self.content_hook(kind:, ctx:)
      policy = agent_policy(ctx)
      return { definitions: [] } unless policy&.can_read_users?

      user = contact_for(ctx)
      return { definitions: [] } unless user

      definitions = [
        {
          type: "text",
          text: "Contact information",
          style: "header"
        }
      ]
      definitions << {
        type: "data-table",
        items: user_attrs.map do |o|
                 { type: "field-value",
                   field: o[:label],
                   value: o[:call].call(user) }
               end
      }

      if policy.can_manage_users?
        definitions << {
          id: "fullcontact-enrich-btn",
          label: "Edit fields",
          type: "button",
          action: {
            type: "submit"
          }
        }
      end

      {
        definitions: definitions
      }
    end

    # Submit Sheet flow webhook URL (optional)
    # Sent when a sheet has been submitted. A sheet is an iframe you’ve loaded in the Messenger that is closed and submitted when the Submit Sheets JS method is called.
    def self.sheet_view(params); end

    def self.agent_policy(ctx)
      agent = ctx[:current_user]
      return unless agent.is_a?(Agent) && agent.persisted?

      policy = AppPolicy.new(ctx[:package].app, user: agent)
      policy if policy.show?
    end

    def self.contact_for(ctx)
      app = ctx[:package].app
      id = ctx[:conversation_participant]
      key = ctx[:conversation_key]

      # A supplied conversation must resolve in this app and agree with the contact.
      unless key.nil?
        return unless key.is_a?(String) && key.present?

        participant_id = app.conversations.where(key: key).pick(:main_participant_id)
        return if participant_id.nil? || (!id.nil? && id.to_s != participant_id.to_s)

        id = participant_id
      end

      return unless id.to_s.match?(/\A[1-9]\d*\z/)

      app.app_users.find_by(id: id)
    end

    private_class_method :agent_policy, :contact_for
  end
end
