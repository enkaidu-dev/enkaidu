require "../../llm"
require "./session_built_in_function"

module Enkaidu
  # Defines a tool / function to load a skill's instructions (and optionally
  # one of its resource files) from the session's skill catalog.
  class LoadSkillFunction < SessionBuiltInFunction
    PARAM_SKILL     = "skill"
    PARAM_RESOURCE  = "resource"
    PARAM_RESOURCES = "include_resources"

    # Maximum number of bytes returned for a skill's instructions.
    SIZE_MAX = 16 * 1024

    # Maximum number of bytes returned for a single resource file. Reference
    # docs and templates are legitimately larger than the instructions cap,
    # and this is an explicit, model-requested read.
    RESOURCE_SIZE_MAX = 64 * 1024

    name "load_skill"

    # By itself, has no side effects
    side_effects SideEffects::None

    description <<-DESC
      Load a skill's instructions by name. Skill resource files may live
      outside the current folder; do not try to read them with the shell
      tool — read them with `load_skill(skill:, resource:)` instead.
      Instructions are capped at #{SIZE_MAX} bytes (16KB) and individual
      resource files at #{RESOURCE_SIZE_MAX} bytes (64KB).
      DESC

    param PARAM_SKILL, type: Param::Type::Str, required: true,
      description: "Name of the skill to load."
    param PARAM_RESOURCE, type: Param::Type::Str, required: false,
      description: "Relative path of a resource file to read (optional)."
    param PARAM_RESOURCES, type: Param::Type::Bool, required: false,
      description: "Set true to also return the manifest of the skill's resource paths."

    runner Runner

    # This defines the runner that is instantiated to
    # execute the function.
    class Runner < SessionBuiltInFunction::Runner(LoadSkillFunction)
      # Implement this method to handle the LLM function call, and return a
      # String with the JSON value.
      def execute(args : JSON::Any) : String
        name = args[PARAM_SKILL]?.try(&.as_s?) ||
               return error_response("Required `#{PARAM_SKILL}` was not specified")

        definition = func.context.current_session.skill_catalog[name]? ||
                     return error_response("Unknown skill: #{name}")

        if resource = args[PARAM_RESOURCE]?.try(&.as_s?)
          read_resource(definition, resource)
        else
          read_instructions(definition, args[PARAM_RESOURCES]?.try(&.as_bool?) || false)
        end
      rescue ex
        error_response(ex.message)
      end

      # Returns the skill's instructions, plus (when `include_resources` is
      # true) a manifest of relative resource paths. Resource contents are
      # never included unless the `resource` param explicitly requested one.
      # On oversize instructions the error is returned *with* the manifest so
      # the model can still fetch what it needs.
      private def read_instructions(definition : Env::SkillDefinition, include_resources : Bool) : String
        instructions = definition.instructions
        if instructions.bytesize > SIZE_MAX
          return {
            name:      definition.name,
            source:    definition.source.to_s,
            root_dir:  definition.root_dir,
            resources: definition.resources,
            error:     "Skill '#{definition.name}' is too big (#{instructions.bytesize} bytes); max is #{SIZE_MAX}.",
          }.to_json
        end

        payload = {
          name:         definition.name,
          source:       definition.source.to_s,
          root_dir:     definition.root_dir,
          instructions: instructions,
        }
        if include_resources
          payload = payload.merge(resources: definition.resources)
        end
        payload.to_json
      end

      # Reads a single resource file from the skill's root directory,
      # rejecting path traversal, missing files, non-regular files, and
      # files larger than RESOURCE_SIZE_MAX.
      private def read_resource(definition : Env::SkillDefinition, resource : String) : String
        root = File.expand_path(definition.root_dir)
        resolved = File.expand_path(resource, root)
        unless resolved.starts_with?(root + File::SEPARATOR)
          return error_response("Resource path escapes the skill directory: #{resource}")
        end

        unless File.exists?(resolved)
          return error_response("Resource not found: #{resource}")
        end
        unless File.file?(resolved)
          return error_response("Resource is not a regular file: #{resource}")
        end

        size = File.size(resolved)
        if size > RESOURCE_SIZE_MAX
          return error_response("Resource '#{resource}' is too big " \
                                "(#{size} bytes); max is #{RESOURCE_SIZE_MAX}.")
        end

        {
          name:     definition.name,
          source:   definition.source.to_s,
          root_dir: definition.root_dir,
          resource: resource,
          content:  File.read(resolved),
        }.to_json
      end
    end
  end
end
