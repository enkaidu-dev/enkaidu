module Enkaidu
  # Profile level configuration facilitates minimal settings that can be specified in the profile folder
  class ProfileConfig < ConfigSerializable
    # Autoload session settings for Enkaidu.
    class AutoLoad < ConfigSerializable
      getter_with_presence mcp_servers, Array(String)?
      getter_with_presence toolsets, Array(String | NamedTuple(name: String, select: Array(String)))?
      getter_with_presence system_prompt_name, String?
    end

    alias ToolSettings = Hash(String, LLM::Function::Settings)

    # Can be set to `nil` to disable inherited auto_load
    getter_with_presence auto_load, AutoLoad?

    # Tracks whether the deprecated `auto_load` section has been migrated into
    # `session` so that `#migrate_auto_load_to_session` is idempotent.
    @[YAML::Field(ignore: true)]
    @[JSON::Field(ignore: true)]
    getter? auto_load_migrated = false

    # Migrate deprecated root-level `auto_load` settings into `session`.
    # `session` settings take priority; a deprecation warning is rendered via
    # `renderer` when `auto_load` is present, plus per-property warnings when
    # an auto_load value is ignored in favor of a session value.
    def migrate_auto_load_to_session(renderer)
      return unless auto_load_present?
      return if auto_load_migrated?
      @auto_load_migrated = true

      renderer.warning_with("The `auto_load` section is deprecated; use `session` instead.",
        markdown: true, help: <<-HELP)
          > The configuration properties `mcp_servers`, `toolsets`, and `system_prompt_name`
          > are available in the `session` section. When specified there, the now deprecated
          > `auto_load` section, if present in the config file, will be ignored.
          HELP

      return unless (autoload = auto_load) &&
                    (autoload.mcp_servers_present? || autoload.toolsets_present? || autoload.system_prompt_name_present?)

      session = @session ||= Session.new
      session.migrate_from_auto_load(autoload, renderer)
      self
    end

    getter cordon : Cordon?
    getter tool_settings : ToolSettings?
    getter session : Session?

    # Force defaults if not specified
    def cordon!
      @cordon ||= Cordon.new
    end
  end
end
