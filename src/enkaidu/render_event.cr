module Enkaidu
  abstract struct RenderEvent
  end

  struct InfoEvent < RenderEvent
    getter message : String
    getter help : String?
    getter? markdown : Bool

    def initialize(@message : String, @help : String? = nil, @markdown : Bool = false)
    end
  end

  struct WarningEvent < RenderEvent
    getter message : String
    getter help : String?
    getter? markdown : Bool

    def initialize(@message : String, @help : String? = nil, @markdown : Bool = false)
    end
  end

  struct ErrorEvent < RenderEvent
    getter message : String
    getter help : String?
    getter? markdown : Bool

    def initialize(@message : String, @help : String? = nil, @markdown : Bool = false)
    end
  end

  struct RespondEvent < RenderEvent
    getter message : String
    getter help : String?
    getter? markdown : Bool

    def initialize(@message : String, @help : String? = nil, @markdown : Bool = false)
    end
  end

  struct UserQueryTextEvent < RenderEvent
    getter query : String
    getter? via_query_queue : Bool

    def initialize(@query : String, @via_query_queue : Bool = false)
    end
  end

  struct UserQueryImageUrlEvent < RenderEvent
    getter url : String

    def initialize(@url : String)
    end
  end

  struct TimeElapsedEvent < RenderEvent
    getter duration : Time::Span
    getter label : String?

    def initialize(@duration : Time::Span, @label : String? = nil)
    end
  end

  struct SessionResetEvent < RenderEvent
    getter old_session : Session
    getter new_session : Session

    def initialize(@old_session : Session, @new_session : Session)
    end
  end

  struct SessionPushedEvent < RenderEvent
    getter depth : Int32
    getter? keep_tools : Bool
    getter? keep_prompts : Bool
    getter? keep_history : Bool

    def initialize(@depth : Int32, @keep_tools : Bool, @keep_prompts : Bool, @keep_history : Bool)
    end
  end

  struct SessionPoppedEvent < RenderEvent
    getter depth : Int32

    def initialize(@depth : Int32)
    end
  end

  struct SessionStackNewEvent < RenderEvent
    getter name : String

    def initialize(@name : String)
    end
  end

  struct SessionStackChangedEvent < RenderEvent
    getter name : String

    def initialize(@name : String)
    end
  end

  struct LlmToolCallEvent < RenderEvent
    getter name : String
    getter args : JSON::Any

    def initialize(@name : String, @args : JSON::Any)
    end
  end

  struct LlmTextEvent < RenderEvent
    getter text : String
    getter? reasoning : Bool
    getter? starting : Bool
    getter? ending : Bool

    def initialize(@text : String, @reasoning : Bool, @starting : Bool = false, @ending : Bool = false)
    end
  end

  struct LlmTextBlockEvent < RenderEvent
    getter text : String
    getter? reasoning : Bool

    def initialize(@text : String, @reasoning : Bool)
    end
  end

  struct LlmImageUrlEvent < RenderEvent
    getter url : String

    def initialize(@url : String)
    end
  end

  struct LlmErrorEvent < RenderEvent
    getter err : NamedTuple(type: LLM::Event, content: JSON::Any) | LLM::Event | String
    getter message : String?

    def initialize(@err : NamedTuple(type: LLM::Event, content: JSON::Any) | LLM::Event | String, @message : String? = nil)
    end

    def self.new(err : Exception, message : String? = nil)
      new(err.message || err.to_s, message)
    end
  end

  struct McpInitializedEvent < RenderEvent
    getter uri : URI | String

    def initialize(@uri : URI | String)
    end
  end

  struct McpToolsFoundEvent < RenderEvent
    getter count : Int32

    def initialize(@count : Int32)
    end
  end

  struct McpToolReadyEvent < RenderEvent
    getter function : LLM::Function | String

    def initialize(@function : LLM::Function | String)
    end
  end

  struct McpPromptsFoundEvent < RenderEvent
    getter count : Int32

    def initialize(@count : Int32)
    end
  end

  struct McpPromptReadyEvent < RenderEvent
    getter prompt : MCPPrompt | String

    def initialize(@prompt : MCPPrompt | String)
    end
  end

  struct McpCallingToolEvent < RenderEvent
    getter uri : URI | String
    getter name : String
    getter args : JSON::Any

    def initialize(@uri : URI | String, @name : String, @args : JSON::Any)
    end
  end

  struct McpCallingToolResultEvent < RenderEvent
    getter uri : URI | String
    getter name : String
    getter result : JSON::Any | String

    def initialize(@uri : URI | String, @name : String, @result : JSON::Any | String)
    end
  end

  struct McpErrorEvent < RenderEvent
    getter ex : Exception

    def initialize(@ex : Exception)
    end
  end
end
