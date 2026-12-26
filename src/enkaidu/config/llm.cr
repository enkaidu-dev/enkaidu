module Enkaidu
  class Config
    # Represents a Language Model configuration within the Enkaidu application.
    class LLM < ConfigSerializable
      # Maps Enkaidu's canonical reasoning effort levels to model-specific wire
      # names, or `nil` (`~` in YAML) to mark a level as unsupported so Enkaidu
      # falls back to the next lower supported level.
      class ThinkMap < ConfigSerializable
        getter_with_presence none, String?
        getter_with_presence low, String?
        getter_with_presence medium, String?
        getter_with_presence high, String?
        getter_with_presence max, String?

        def after_initialize
          super
        end

        def to_reasoning_map : ::LLM::ReasoningMap
          map = ::LLM::ReasoningMap.new
          map[::LLM::Reasoning::None] = @none if none_present?
          map[::LLM::Reasoning::Low] = @low if low_present?
          map[::LLM::Reasoning::Medium] = @medium if medium_present?
          map[::LLM::Reasoning::High] = @high if high_present?
          map[::LLM::Reasoning::Max] = @max if max_present?
          map
        end
      end

      # Settings for a provider (inherited by its models) or an individual model.
      class Settings < ConfigSerializable
        getter_with_presence exclude_past_reasoning, Bool | Int32?
        getter_with_presence think, ::LLM::Reasoning?
        getter_with_presence think_map, ThinkMap?
        getter_with_presence temperature, Int32 | Float32?
      end

      # Represents a Model within an LLM.
      class Model < ConfigSerializable
        alias Settings = LLM::Settings

        getter name : String
        getter model : String
        getter settings : Settings?
      end

      getter provider : String
      getter tls_cert_file : String?
      getter settings : Settings?
      getter models : Array(Model)?
      # Use this to populate environment variables for the specific
      # provider and they will be passed through
      getter env = {} of String => String
    end
  end
end
