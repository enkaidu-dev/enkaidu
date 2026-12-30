require "./session"

module Enkaidu
  # Stack of sessions
  class SessionStack
    enum Retain
      None
      LastFull
      LastOutline
      Session
      SessionOutline
    end

    @session_stack = [] of Session

    getter name : String
    getter interrupt_handler : InterruptHandler

    def initialize(@name, session : Session)
      @interrupt_handler = session.interrupt_handler
      @session_stack.push session
    end

    def session
      @session_stack.last
    end

    def depth
      @session_stack.size
    end

    def push_session(keep_tools = true, keep_prompts = true, keep_history = true,
                     system_prompt_name : String? = nil, exclude_last_turn = false,
                     sub_agent = false, renderer : SessionRenderer? = nil,
                     model : String? = nil, toolsets : Array(Env::SubAgentDefinition::ToolsetSpec)? = nil,
                     sub_agent_guidance : String? = nil,
                     allow_global_state : Bool? = nil,
                     allow_shell_commands : Bool? = nil,
                     allow_skills : Bool? = nil) : Nil
      @session_stack.push Session.new(fork_from: session,
        keep_tools: keep_tools,
        keep_prompts: keep_prompts,
        keep_history: keep_history,
        system_prompt_name: system_prompt_name,
        exclude_last_turn: exclude_last_turn,
        sub_agent: sub_agent,
        renderer: renderer,
        model: model,
        toolsets: toolsets,
        sub_agent_guidance: sub_agent_guidance,
        allow_global_state: allow_global_state,
        allow_shell_commands: allow_shell_commands,
        allow_skills: allow_skills)
    end

    def pop_session_with_transformed_response(prompt_prefix : String, new_response : String, replace : Bool = false, &)
      if @session_stack.size > 1
        prev = @session_stack.pop
        yield true # We're back in the parent session

        # Should we replace parent's chat history?
        session.erase_history if replace
        prev.append_last_response_as_prompt(to: session, prompt_prefix: prompt_prefix, new_response: new_response)
      end
      false
    end

    def pop_session(retain : Retain, replace : Bool = false, &)
      if @session_stack.size > 1
        prev = @session_stack.pop
        yield true # We're back in the parent session

        # Should we replace parent's chat history?
        session.erase_history if replace

        # Should we bring any back?
        case retain
        when .last_full?
          prev.append_conversations(to: session, which: LLM::Conversation::LatestFull)
        when .last_outline?
          prev.append_conversations(to: session, which: LLM::Conversation::LatestOuter)
        when .session?
          prev.append_conversations(to: session, which: LLM::Conversation::SessionFull)
        when .session_outline?
          prev.append_conversations(to: session, which: LLM::Conversation::SessionOuter)
        else
          # none
        end
        return true
      end
      false
    end
  end
end
