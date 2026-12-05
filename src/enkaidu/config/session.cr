module Enkaidu
  class ProfileConfig
    # Session configuration settings for Enkaidu.
    class Session < ConfigSerializable
      # Streaming chat enabled by default
      getter_with_presence? streaming, true

      # Quiet mode disabled by default
      getter_with_presence? quiet, false

      # Readonly mode disallows built-in tools when enabled; disabled by default
      getter_with_presence? readonly, false

      # Disallowed by default, set to `true` to disallow
      getter_with_presence? allow_tool_discovery, false
      getter_with_presence? allow_sub_agents, false
      getter_with_presence? allow_global_state, false
      getter_with_presence? allow_shell_commands, false

      getter_with_presence provider_type, String?
      getter_with_presence model, String?
      getter_with_presence input_history_file, String?

      # Excluding reasoning in "past turn" chat responses to LLM disabled by default
      # Nil and False mean no exclusion.
      getter_with_presence exclude_past_reasoning, Bool | Int32?

      # Repetition tripwire enabled by default for detecting degenerate model output loops
      getter_with_presence? repetition_tripwire, true

      # Auto-load settings (successors of the deprecated root-level `auto_load`
      # section); see `ProfileConfig#migrate_auto_load_to_session`
      getter_with_presence mcp_servers, Array(String)?
      getter_with_presence toolsets, Array(String | NamedTuple(name: String, select: Array(String)))?
      getter_with_presence system_prompt_name, String?

      def initialize; end

      protected def merge(from : Session)
        # Booleans
        {% for name in [
                         :streaming, :quiet, :readonly,
                         :allow_tool_discovery, :allow_sub_agents, :allow_global_state,
                         :allow_shell_commands, :repetition_tripwire,
                       ] %}
        @{{ name.id }} = from.{{ (name + '?').id }} if from.{{ name.id }}_present?
        {% end %}
        # Non-booleans
        {% for name in [
                         :provider_type, :model, :exclude_past_reasoning, :input_history_file,
                         :mcp_servers, :toolsets, :system_prompt_name,
                       ] %}
        @{{ name.id }} = from.{{ name.id }} if from.{{ name.id }}_present?
        {% end %}
      end

      # Migrate deprecated root-level `auto_load` property values into this
      # session. Existing session values take priority; a warning is rendered
      # via `renderer` for each auto_load value that is ignored.
      def migrate_from_auto_load(auto_load : AutoLoad, renderer)
        if val = auto_load.mcp_servers
          if mcp_servers_present?
            renderer.warning_with("The `auto_load.mcp_servers` setting will be ignored because `session.mcp_servers` is set.")
          else
            @mcp_servers = val
            @mcp_servers_present = true
          end
        end

        if val = auto_load.toolsets
          if toolsets_present?
            renderer.warning_with("The `auto_load.toolsets` setting will be ignored because `session.toolsets` is set.")
          else
            @toolsets = val
            @toolsets_present = true
          end
        end

        if val = auto_load.system_prompt_name
          if system_prompt_name_present?
            renderer.warning_with("The `auto_load.system_prompt_name` setting will be ignored because `session.system_prompt_name` is set.")
          else
            @system_prompt_name = val
            @system_prompt_name_present = true
          end
        end
        self
      end
    end
  end
end
