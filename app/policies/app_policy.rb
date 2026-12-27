class AppPolicy < ActionPolicy::Base
  authorize :user
  authorize :role, optional: true
  authorize :owner, optional: true
  authorize :app, optional: true

  def index?
    # allow everyone to perform "index" activity on posts
    true
  end

  %w[
    all
    user_state
    platform
    apps_create_new_app
    settings_app_settings
    app_settings
    fixed_app_packages
    quick_replies
    app_packages
    help_center
    platform
    segments
    reports
    settings
    conversations_customize
    conversations
    customize_inbox
    customize_home_apps
    platform_segments
    assignment_rules
    users
    dashboard
    campaigns
    routing_bots
    reports
    messenger_settings
    outgoing_webhooks
    oauth_applications
    api_access
    team
    teams
    conversation_customizations
  ].each do |namespace|
    %w[manage read write].each do |verb|
      define_method "can_#{verb}_#{namespace}?" do |*_my_arg|
        return false unless agent_only?

        find_role_by_resource
        return true if @owner.is_a?(TrueClass)

        PermissionsService.allowed_access_to?(@role&.role, namespace, verb)
      end
    end
  end

  def can_manage_profile?
    agent_only? && (can_manage_team? || @record == @user)
  end

  def find_role_by_resource
    return false unless agent_only?

    if @record.is_a?(App)
      return @owner ||= true if @record.owner_id == @user.id

      @role ||= @record.roles.find_by(agent_id: @user.id)
    elsif @record.respond_to?(:app)
      return @owner ||= true if @record.app.owner_id == @user.id

      @role ||= @record.app.roles.find_by(agent_id: @user.id)
    elsif @app.present?
      return @owner ||= true if @app.owner_id == @user.id

      @role ||= @app.roles.find_by(agent_id: @user.id)
    end
  end

  def show?
    return false unless agent_only?

    record.owner_id == user.id || record.roles.where(
      agent_id: user.id
    ).any?
  end

  def agent_only?
    user.is_a?(Agent)
  end

  def invite_user?
    manage?
  end

  def create_app?
    agent_only? && user.can_create_apps?
  end

  def manage?
    return false unless agent_only?

    record.owner_id == user.id || record.roles.where(
      agent_id: user.id
    ).tagged_with("manage").any?
  end

  def update_agent?
    return false unless agent_only?

    role.app.owner_id == user.id ||
      role.agent.id == record.id ||
      role.access_list.include?("manage")
  end

  def update_agent_role?
    return false unless agent_only?

    role.app.owner_id == user.id ||
      role.access_list.include?("manage") ||
      role.access_list.include?("admin")
  end

  def destroy_agent_role?
    update_agent_role?
  end

  def update?
    agent_only? && (user.admin? || user.id == record.user_id)
  end
end
