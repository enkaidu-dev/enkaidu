module Enkaidu
  # Config parsing error
  alias ConfigParseError = YAML::ParseException

  class MacroSyntaxError < Exception; end

  CONFIG_EXTENSIONS = [".yaml", ".yml"]
  CONFIG_FORMATS    = ["YAML"]

  # When more than one default file is found, because we support
  # more than one extension for YAML
  class TooManyDefaultConfigFiles < Exception
    def initialize(files)
      super("Use one default config file format; only one allowed! Found: #{files.join(", ")}")
    end
  end

  # Not an expected config file (by extension)
  class UnknownConfigFileFormat < Exception
    def initialize(file_name)
      super("Unknown config file format, only {#{CONFIG_EXTENSIONS.join('|')}} supported! Cannot use: #{file_name}")
    end
  end
end
