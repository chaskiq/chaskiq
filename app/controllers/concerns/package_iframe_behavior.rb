# frozen_string_literal: true

module PackageIframeBehavior
  extend ActiveSupport::Concern

  class InvalidFrame < StandardError; end

  def package_iframe
    html = if params.key?(:token)
             signed_package_frame(params[:token])
           else
             widget_package_frame(params[:data])
           end
    raise InvalidFrame unless html.is_a?(String)

    response.headers.delete "X-Frame-Options"
    render html: html.html_safe, layout: false # rubocop:disable Rails/OutputSafety
  rescue InvalidFrame, ActiveSupport::MessageVerifier::InvalidSignature, PublicUrlFetcher::Error
    head :unprocessable_entity
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  def package_iframe_internal
    # TODO: securize this:
    # validate convesation_key & message_key
    # if params['conversation_id']
    #  conversation = Conversation.find_by(key: params['conversation_key'])
    #  app = conversation.app
    # else

    app = AppUser.find(params[:user]["id"]).app
    # end

    presenter = app.app_package_integrations
                   .joins(:app_package)
                   .find_by("app_packages.name": params["package"])
                   .presenter

    opts = {
      app_key: app.key,
      user: params[:user],
      field: params.dig(:data, :field),
      values: params.dig(:data, :values)
    }

    opts.merge!({
                  conversation_key: params.dig(:data, :conversation_key),
                  message_key: params.dig(:data, :message_key)
                })

    html = presenter.sheet_view(opts)

    # rubocop:disable Rails/OutputSafety
    response.headers.delete "X-Frame-Options"
    render html: html.html_safe, layout: false
    # rubocop:enable Rails/OutputSafety
  end

  private

  def signed_package_frame(token, expected_integration: nil)
    raise InvalidFrame unless token.is_a?(String)

    claims = CHASKIQ_FRAME_VERIFIER.verify(token)
    raise InvalidFrame unless claims.is_a?(Hash)

    data = claims.with_indifferent_access
    integration = AppPackageIntegration.find(data[:package_id])
    app = integration.app
    # Older native presenters sign the numeric app ID, others sign the public key.
    raise InvalidFrame unless [app.id.to_s, app.key].include?(data[:app_id].to_s)
    raise InvalidFrame unless integration.app_package.name.casecmp?(params[:package])
    raise InvalidFrame if integration.external_package? || (expected_integration && integration != expected_integration)

    data[:current_user] = CHASKIQ_FRAME_VERIFIER.verify(params[:user_token]) if params[:user_token].present?
    integration.presenter.sheet_view(data)
  end

  def widget_package_frame(raw)
    raise InvalidFrame unless raw.is_a?(String)

    envelope = JSON.parse(raw)
    frame = envelope["data"] if envelope.is_a?(Hash)
    raise InvalidFrame unless frame.is_a?(Hash) && frame["app_id"].is_a?(String) && frame["id"].is_a?(String)
    raise InvalidFrame unless frame["id"].casecmp?(params[:package])

    @app = App.find_by!(key: frame["app_id"])
    integration = @app.find_app_package(frame["id"])
    raise ActiveRecord::RecordNotFound unless integration

    action = frame["field"]["action"] if frame["field"].is_a?(Hash)
    raise InvalidFrame unless action.is_a?(Hash)

    user = frame_user(frame)
    if frame.key?("conversation_key") || frame.key?("message_key")
      message = ConversationPart.package_frame_for(user, frame["conversation_key"], frame["message_key"])
      raise InvalidFrame unless message && message.frame_package_name == integration.app_package.name
    end

    return external_package_frame(integration, frame, action, user) if integration.external_package?

    native_package_frame(integration, frame, action["url"], user)
  rescue JSON::ParserError
    raise InvalidFrame
  end

  def external_package_frame(integration, frame, action, user)
    endpoint = integration.app_package.sheet_url
    raise InvalidFrame if endpoint.blank? || (action.key?("url") && action["url"] != endpoint)

    data = frame.except("enc_data", "session_id")
    html = PublicUrlFetcher.post_json(endpoint, { data: data, user: user })
    response.headers["Content-Security-Policy"] = "sandbox allow-scripts allow-forms"
    response.headers["Referrer-Policy"] = "no-referrer"
    html
  end

  def native_package_frame(integration, frame, url, user)
    name = integration.app_package.name
    if url.is_a?(String) && url.start_with?("/package_iframe/#{name}?")
      token = Rack::Utils.parse_query(URI.parse(url).query)["token"]
      return signed_package_frame(token, expected_integration: integration)
    end
    raise InvalidFrame unless url == "/package_iframe_internal/#{name}"

    data = frame.with_indifferent_access.merge(
      app_key: @app.key, package: integration, package_id: integration.id, user: user
    )
    integration.presenter.sheet_view(data)
  rescue URI::InvalidURIError
    raise InvalidFrame
  end

  def frame_user(frame)
    credentials = frame["enc_data"]
    profile = @app.decrypt(credentials)
    email = profile[:email]
    if email.blank? && @app.encryption_enabled? && credentials.is_a?(Hash) && credentials["email"].is_a?(String) &&
       credentials["identifier_key"].is_a?(String) && @app.compare_user_identifier(credentials)
      email = credentials["email"]
    end
    return @app.app_users.users.find_by(email: email) if email.present?

    session_id = frame["session_id"].presence || cookies[cookie_namespace]
    @app.app_users.find_by(session_id: session_id) if session_id.is_a?(String) && session_id.present?
  end
end
