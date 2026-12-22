require "./session_stack"
require "./scoped_renderer"

require "../sucre/key_value_store"

module Enkaidu
  # Manager a stack of sessions
  class SessionManager
    @stacks = {} of String => SessionStack

    getter current : SessionStack

    def trigger_interrupt! : Bool
      current.interrupt_handler.trigger!
    end

    # Maintain a global key/value state in memory
    getter global_state : KeyValueStore::InMemory

    # Coordinates interactive user prompts across sub-agents
    getter prompt_mutex = Mutex.new

    # The app / runtime can inject tools that are available to all sessions
    protected getter injected_tools = [] of LLM::LocalFunction

    def initialize(session : Session)
      @current = SessionStack.new("prime", session)
      @global_state = KeyValueStore::InMemory.new
      @stacks[current.name] = current
    end

    # Inject functions / tools that will be available in all sessions
    def inject_function(tool : LLM::LocalFunction)
      injected_tools << tool
    end

    def deploy_injected_functions(session)
      # Always enable tool for scheduling a prompt for Enkaidu.
      injected_tools.each do |tool|
        session.chat.with_tool(tool)
      end
    end

    # Reset the named session stack and, optionally, load a given saved session.
    def reset_session_stack(name : String,
                            load_session_io : IO? = nil, &)
      if old_stack = @stacks[name]?
        old_session = old_stack.session
        new_session = Session.new(old_session.renderer, old_session.opts,
          unique_model_name: old_session.unique_model_name,
          load_session_io: load_session_io)

        new_session.renderer.session_reset(old_session, new_session)

        deploy_injected_functions(new_session)

        # over-write
        @stacks[name] = new_stack = SessionStack.new(name, new_session)

        # detect if replacing current session stack
        @current = new_stack if current == old_stack

        # auto load config iff not loading a saved session
        new_session.auto_load unless load_session_io

        # inform caller about new session
        yield new_session
      else
        raise ArgumentError.new("Unknown session stack: #{name}")
      end
    end

    # Creates a new named session stack and switches to it
    def new_session_stack(name : String, model_name : String?, &)
      raise ArgumentError.new("Session stack already exist with that name: #{name}") if has_session_stack?(name)

      curr_session = current.session
      session = Session.new(curr_session.renderer, curr_session.opts,
        unique_model_name: model_name)
      deploy_injected_functions(session)
      @stacks[name] = SessionStack.new(name, session)
      yield session
      goto_session_stack(name)
      session.auto_load
    end

    def has_session_stack?(name : String)
      @stacks.has_key? name
    end

    def goto_session_stack(name : String)
      @current = @stacks[name]
    end

    # Push a session in current stack, make a query, and then extract the session outline
    # before popping the session. Return the extracted session as a JSON string,
    # or `nil` on error. Track when it's a sub-agent so we can report how many sub-agents are nested
    def ask_forked_session(query : String, keep_history = false, exclude_last_turn = false,
                           sub_agent = false,
                           render_mode : ScopedRenderer::Mode = ScopedRenderer::Mode::Passthrough,
                           model : String? = nil,
                           toolsets : Array(Env::SubAgentDefinition::ToolsetSpec)? = nil,
                           mcp_servers : Array(String)? = nil,
                           sub_agent_guidance : String? = nil,
                           allow_global_state : Bool? = nil,
                           allow_shell_commands : Bool? = nil,
                           allow_skills : Bool? = nil,
                           tool_context : ToolContext? = nil) : String?
      stack = current
      fork_renderer = if sub_agent
                        ScopedRenderer.new(parent: stack.session.renderer,
                          mode: render_mode,
                          prompt_mutex: @prompt_mutex)
                      end
      stack.push_session(keep_history: keep_history,
        keep_tools: true, keep_prompts: true,
        exclude_last_turn: exclude_last_turn,
        sub_agent: sub_agent,
        renderer: fork_renderer,
        model: model,
        toolsets: toolsets,
        sub_agent_guidance: sub_agent_guidance,
        allow_global_state: allow_global_state,
        allow_shell_commands: allow_shell_commands,
        allow_skills: allow_skills)
      session = stack.session
      opened_mcp_conns = [] of McpConnection
      begin
        inject_forked_capability_tools(session, tool_context, allow_global_state, allow_shell_commands, allow_skills) if tool_context
        if mcp_servers
          mcp_servers.each do |name|
            next if session.mcp_connections.any? { |conn| conn.config_name == name }
            before_conns = session.mcp_connections.dup
            session.use_mcp_by(name)
            session.mcp_connections.each do |conn|
              opened_mcp_conns << conn unless before_conns.includes?(conn)
            end
          end
        end
        session.renderer.session_pushed(depth: stack.depth, keep_history: keep_history,
          keep_tools: true, keep_prompts: true)
        session.ask_sync(query)
        session.chat.extract_conversations(LLM::Conversation::SessionOuter)
      ensure
        opened_mcp_conns.each do |conn|
          session.disconnect_mcp(conn)
        end
        stack.pop_session(SessionStack::Retain::None) do
          session.renderer.session_popped(depth: stack.depth)
        end
      end
    end

    private def inject_forked_capability_tools(session : Session, tool_context : ToolContext,
                                               allow_global_state : Bool?, allow_shell_commands : Bool?,
                                               allow_skills : Bool?) : Nil
      existing = Set(String).new
      session.chat.each_tool { |tool| existing << tool.name }

      if allow_global_state == true
        session.chat.with_tool GlobalStateGetFunction.new(tool_context) unless existing.includes?("global_state_get")
        session.chat.with_tool GlobalStateSetFunction.new(tool_context) unless existing.includes?("global_state_set")
      end
      if allow_shell_commands == true
        session.chat.with_tool ShellCommandFunction.new(tool_context) unless existing.includes?("shell_command")
      end
      if allow_skills != false && !session.skill_catalog.empty?
        session.chat.with_tool LoadSkillFunction.new(tool_context) unless existing.includes?("load_skill")
      end
    end

    def each(&)
      @stacks.each do |name, stack|
        yield name, stack
      end
    end
  end
end
