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
    @session_manager : SessionManager?
    @session : Session?

    def initialize(@renderer : SessionRenderer,
                   @config : Config,
                   @session_manager : SessionManager? = nil,
                   @cordon_policy : Cordon::Policy? = nil,
                   @session : Session? = nil)
    end

    def session_manager : SessionManager
      @session_manager || raise UnexpectedError.new("SessionManager not available in ToolContext")
    end

    def global_state
      session_manager.global_state
    end

    def current_session : Session
      @session || session_manager.current.session
    end

    def with_progress(label : String, &)
      current_session.with_progress(label) do |progress|
        yield progress
      end
    end
  end
end
