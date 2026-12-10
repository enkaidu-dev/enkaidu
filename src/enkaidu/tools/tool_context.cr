require "../config"
require "../session_renderer"
require "../session_manager"

module Enkaidu
  # Narrow context passed to SessionBuiltInFunction instances, controlling
  # what capabilities system tools can access without exposing the full Runtime.
  struct ToolContext
    def renderer : SessionRenderer
      current_session.renderer
    end

    getter config : Config
    getter cordon_policy : Cordon::Policy?
    getter session_manager : SessionManager

    def initialize(@renderer : SessionRenderer,
                   @config : Config,
                   @session_manager : SessionManager,
                   @cordon_policy : Cordon::Policy? = nil)
    end

    def global_state
      session_manager.global_state
    end

    def current_session : Session
      session_manager.current.session
    end
  end
end
