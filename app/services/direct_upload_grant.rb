# frozen_string_literal: true

class DirectUploadGrant
  class Error < StandardError; end

  def self.principal(request:, agent: nil, app: nil)
    if agent.is_a?(Agent)
      raise Error, "Upload not authorized" if agent.access_locked?

      return agent
    end

    session_id = request.headers["SESSION-ID"]
    raise Error, "Upload not authorized" if session_id.blank?

    app ||= App.find_by(key: request.headers["APP"])
    raise Error, "Upload not authorized" unless app && OriginValidator.new(app: app.domain_url, host: request.origin.to_s).is_valid?

    user = app.app_users.find_by(session_id: session_id)
    raise Error, "Upload not authorized" if user.blank? || user.blocked?

    user
  rescue OriginValidator::NonAcceptedOrigin, Addressable::URI::InvalidURIError
    raise Error, "Upload not authorized"
  end
end
