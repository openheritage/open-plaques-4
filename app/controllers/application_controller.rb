class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern
  around_action :bot_blocker
  before_action :set_locale, :set_global_meta_tags
  before_action :authenticate_user!, if: :railspress_admin?

  layout "zenblog"

  class UnAuthorised < StandardError; end

  rescue_from UnAuthorised, with: :handle_unauthorised

  def authenticate_admin!
    raise UnAuthorised, "NotAuthorised" unless current_user.try(:is_admin?)
  end

  def permitted_show_params
    params.permit(
      :area_id,
      :country_id,
      :filter,
      :format,
      :id,
      :page
    )
  end

  private

  def bot_blocker
    http_user_agent = request.env["HTTP_USER_AGENT"]&.downcase || ""
    is_meta = http_user_agent.include?("meta-")
    is_semrush = http_user_agent.include?("semrush")
    is_terracotta = http_user_agent.include?("terracotta")
    is_the_knowledge_ai = http_user_agent.include?("the knowledge ai")
    is_winhttp = http_user_agent.include?("winhttp")
    clicked_the_honey = %r{/i-am-a-bot}.match?(request.path)
    is_banned = %w[ 122.35.200.150 122.3.152.157].include?(request.ip.to_s)
    is_a_bot = clicked_the_honey ||
               (http_user_agent.include?("bot") && !http_user_agent.include?("mastodon")) ||
               http_user_agent.include?("crawler") ||
               http_user_agent.include?("bingpreview") ||
               http_user_agent.include?("bubing") ||
               http_user_agent.include?("mozilla/5.0 applewebkit") ||
               http_user_agent.include?("slurp") ||
               http_user_agent.include?("spider") ||
               http_user_agent.include?("java/") ||
               is_meta ||
               is_semrush ||
               is_terracotta ||
               is_the_knowledge_ai ||
               is_winhttp ||
               is_banned
    is_a_data_request = [ "application/json", "application/xml", "application/kml" ].include?(request.format)
    puts "USERAGENT: #{"not-" unless is_a_bot}bot '#{http_user_agent}' #{request.ip} -> #{request.format} #{request.path}"
    is_not_following_robots_txt = clicked_the_honey ||
                                  is_a_data_request ||
                                  request.path.end_with?("/new") ||
                                  request.path.end_with?("/edit") ||
                                  %r{/people}.match?(request.path) ||
                                  %r{/places}.match?(request.path) ||
                                  %r{/plaques}.match?(request.path) ||
                                  %r{/organisation}.match?(request.path) ||
                                  %r{/photographers}.match?(request.path) ||
                                  %r{/roles}.match?(request.path) ||
                                  %r{/verbs}.match?(request.path) ||
                                  %r{/todo}.match?(request.path) ||
                                  %r{/series}.match?(request.path) ||
                                  %r{/photos}.match?(request.path)
    if is_semrush ||
       is_the_knowledge_ai ||
       (is_a_bot && is_not_following_robots_txt)
      puts "BLOCKED: #{http_user_agent} #{request.ip}"
      render json: { error: "no-bots" }.to_json, status: 406 and return
    end
    yield
  end

  def handle_unauthorised
    redirect_to root_path, alert: "You are not authorised to access this page."
    
    # Or for JSON/API endpoints:
    # render json: { error: "Unauthorised" }, status: :unauthorized
  end

  def railspress_admin?
    request.path.start_with?("/railspress/admin")
  end

  def set_global_meta_tags
    set_meta_tags author: "Open Plaques"
    set_meta_tags description: "Commemorative plaques of the world"
    set_meta_tags open_graph: {
      type: :website,
      url: url_for(only_path: false),
      image: view_context.root_url[0...-1] + view_context.image_path("openplaques.png"),
      title: "Open Plaques",
      description: "Documenting the historical links between people and places, as recorded by commemorative plaques"
    }
    set_meta_tags twitter: {
      card: "summary_large_image",
      site: "@openplaques",
      title: "Open Plaques",
      image: {
        _: view_context.root_url[0...-1] + view_context.image_path("openplaques.png"),
        width: 100,
        height: 100
      }
    }
  rescue
  end

  def set_locale
    I18n.locale = params[:locale] || I18n.default_locale
  end
end
