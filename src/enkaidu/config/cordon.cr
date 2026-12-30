module Enkaidu
  class ProfileConfig
    class Cordon < ConfigSerializable
      class Policy < ConfigSerializable
        # Allow network access
        getter_with_presence? allow_network, false
        # Add read-only access to specific paths
        getter read_only_paths = [] of String
        # Add read-write access to specific paths
        getter read_write_paths = [] of String
        # Allow these env variables through into the Cordon
        getter allow_env = {} of String => String
        # Allow GPU from inside Cordon
        getter_with_presence? allow_gpu, false

        def initialize; end
      end

      class Workspace < ConfigSerializable
        class UsingRuby < ConfigSerializable
          getter ruby_path : String
        end

        class UsingPython < ConfigSerializable
          getter venv_path : String
        end

        class UsingCrystal < ConfigSerializable
          getter shared_cache_path : String
        end

        class UsingCUDA < ConfigSerializable
          getter cuda_path : String
        end

        # If using brew, enable this so we can enable access to commands
        # within brew's environment
        getter? using_brew = false

        # Enable this to access platform / OS system development tools inside Cordon
        getter? using_system_dev = false

        # Enable this to access CUDA inside Cordon
        getter using_cuda : (Bool | UsingCUDA)? = nil

        # If using ruby, set to true unless using a toolchain manager; in latter
        # case use a map with `path` property to point to your ruby executable
        # so we can work out paths to allow access from inside the cordon
        getter using_ruby : (Bool | UsingRuby)? = nil

        # If using Crystal, set to true to use the shared cache path in $HOME
        # or set a path to use explicitly
        getter using_crystal : (Bool | UsingCrystal)? = nil

        # If using python, set to true unless using a virtual env; in latter
        # case use a map with `venv_path` propert to point to your venv path
        # so we can work out paths to allow access from inside the cordon
        getter using_python : (Bool | UsingPython)? = nil

        protected def initialize; end
      end

      enum Mode
        # This runs shell commands in a cordon, Enkaidu runs normally
        COMMANDS
        # This disables cordon
        UNSAFE
      end

      # Enable cordoning agent by default
      getter_with_presence mode, Mode?
      # Default policy doesn't add anything to defaults
      getter_with_presence policy, Policy?
      # Configure workspace to indicate if using brew, python, ruby etc.
      getter_with_presence workspace, Workspace?
      # Confirm cordon is working by running and reporting on some tests; default to true.
      getter_with_presence? confirm, true

      def initialize
        @mode = Mode::COMMANDS
        @policy = Policy.new
        @workspace = Workspace.new
      end

      protected def merge(from : Cordon)
        {% for name in [:mode, :policy, :workspace] %}
        @{{ name.id }} = from.{{ name.id }} if from.{{ name.id }}_present?
        {% end %}

        @confirm = from.confirm? unless confirm_present?
      end
    end
  end
end
