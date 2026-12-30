require "../../../spec_helper"
require "../../../support/enkaidu_session_helpers"

# Keep execution independent of local shell, permissions, and cordon configuration.
class ShellCommandTestFunction < Enkaidu::ShellCommandFunction
  def allowed_commands : Array(String)
    ["test-command"]
  end

  def approved_commands : Array(String)
    ["test-command"]
  end

  def network_allowed_commands : Array(String)
    ["make", "git fetch"]
  end

  def run_with_cordon : CordonHow
    CordonHow::None
  end
end

class ShellCommandTimeoutTestFunction < ShellCommandTestFunction
  def default_timeout : Time::Span
    120.seconds
  end

  def command_timeouts : Hash(String, Time::Span?)
    {
      "make"      => 600.seconds,
      "make test" => 1800.seconds,
      "long_task" => nil,
    } of String => Time::Span?
  end
end

class ShellCommandTestRunner < Enkaidu::ShellCommandFunction::Runner
  def run_command(cmd)
    {exit_code: 0, stdout: "out", stderr: "err"}
  end
end

Spectator.describe Enkaidu::ShellCommandFunction do
  include LLMSpecHelpers

  it "returns output inline for absent, empty, and whitespace-only prefixes" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      runtime = Enkaidu::Runtime.new(options, renderer)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: runtime.session_manager,
        cordon_policy: runtime.cordon_policy,
      )
      runner = ShellCommandTestRunner.new(ShellCommandTestFunction.new(tool_context))

      [nil, "", "  \t\n"].each do |prefix|
        args = {"command" => "test-command", "save_path" => prefix}
        args.delete("save_path") if prefix.nil?
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["output"]["stdout"]["content"].as_s).to eq("out")
        expect(result["output"]["stderr"]["content"].as_s).to eq("err")
        expect(result["output"]["stdout_file"]?).to be_nil
      end
    end
  end

  it "saves both streams using underscore suffixes for a non-blank prefix" do
    with_ollama_envs do
      renderer = EnkaiduWiretapTestRenderer.new
      options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
      runtime = Enkaidu::Runtime.new(options, renderer)
      tool_context = Enkaidu::ToolContext.new(
        renderer: renderer,
        config: options.config,
        session_manager: runtime.session_manager,
        cordon_policy: runtime.cordon_policy,
      )
      runner = ShellCommandTestRunner.new(ShellCommandTestFunction.new(tool_context))
      prefix = "spec/tmp_shell_command_output"
      stdout_path = "#{prefix}_stdout.txt"
      stderr_path = "#{prefix}_stderr.txt"
      begin
        args = {"command" => "test-command", "save_path" => prefix, "overwrite" => true}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["output"]["stdout_file"].as_s).to eq(File.expand_path(stdout_path))
        expect(result["output"]["stderr_file"].as_s).to eq(File.expand_path(stderr_path))
        expect(File.read(stdout_path)).to eq("out")
        expect(File.read(stderr_path)).to eq("err")
      ensure
        File.delete?(stdout_path)
        File.delete?(stderr_path)
      end
    end
  end

  context "in readonly mode" do
    it "rejects non-tmp/ save_paths" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        runtime = Enkaidu::Runtime.new(options, renderer)
        ro_config = Enkaidu::Config.from_json(%({"session": {"readonly": true}}))
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: ro_config,
          session_manager: runtime.session_manager,
          cordon_policy: runtime.cordon_policy,
        )
        runner = ShellCommandTestRunner.new(ShellCommandTestFunction.new(tool_context))
        args = {"command" => "test-command", "save_path" => "spec/tmp_shell_command_readonly"}
        result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
        expect(result["error"].as_s).to match(/readonly mode.*tmp\//)
      end
    end

    it "allows tmp/ save_paths" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        runtime = Enkaidu::Runtime.new(options, renderer)
        ro_config = Enkaidu::Config.from_json(%({"session": {"readonly": true}}))
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: ro_config,
          session_manager: runtime.session_manager,
          cordon_policy: runtime.cordon_policy,
        )
        runner = ShellCommandTestRunner.new(ShellCommandTestFunction.new(tool_context))
        prefix = "tmp/shell_command_readonly_#{Random.rand(100_000)}"
        stdout_path = "#{prefix}_stdout.txt"
        stderr_path = "#{prefix}_stderr.txt"
        begin
          args = {"command" => "test-command", "save_path" => prefix, "overwrite" => true}
          result = JSON.parse(runner.execute(JSON.parse(args.to_json)))
          expect(result["output"]["stdout_file"].as_s).to eq(File.expand_path(stdout_path))
          expect(result["output"]["stderr_file"].as_s).to eq(File.expand_path(stderr_path))
          expect(File.read(stdout_path)).to eq("out")
          expect(File.read(stderr_path)).to eq("err")
        ensure
          File.delete?(stdout_path)
          File.delete?(stderr_path)
        end
      end
    end
  end

  describe "#network_access_allowed?" do
    it "matches exact command or prefix followed by a space, not partial words" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        runtime = Enkaidu::Runtime.new(options, renderer)
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: options.config,
          session_manager: runtime.session_manager,
          cordon_policy: runtime.cordon_policy,
        )
        runner = ShellCommandTestRunner.new(ShellCommandTestFunction.new(tool_context))

        expect(runner.network_access_allowed?("make")).to be_true
        expect(runner.network_access_allowed?("make test")).to be_true
        expect(runner.network_access_allowed?("git fetch origin")).to be_true
        expect(runner.network_access_allowed?("makedir foo")).to be_false
        expect(runner.network_access_allowed?("git status")).to be_false
      end
    end

  describe "#timeout_for" do
    it "defaults to 3600 seconds and clamps timeout_seconds to 3600 max" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        runtime = Enkaidu::Runtime.new(options, renderer)
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: options.config,
          session_manager: runtime.session_manager,
          cordon_policy: runtime.cordon_policy,
        )
        func = ShellCommandTestFunction.new(tool_context)
        expect(func.default_timeout).to eq(3600.seconds)
        expect(func.timeout_for("anything")).to eq(3600.seconds)
      end
    end

    it "resolves per-prefix timeouts using longest match and treats nil as no timeout" do
      with_ollama_envs do
        renderer = EnkaiduWiretapTestRenderer.new
        options = EnkaiduWiretapTestOptions.new(renderer, "ollama")
        runtime = Enkaidu::Runtime.new(options, renderer)
        tool_context = Enkaidu::ToolContext.new(
          renderer: renderer,
          config: options.config,
          session_manager: runtime.session_manager,
          cordon_policy: runtime.cordon_policy,
        )
        func = ShellCommandTimeoutTestFunction.new(tool_context)
        expect(func.timeout_for("make")).to eq(600.seconds)
        expect(func.timeout_for("make test")).to eq(1800.seconds)
        expect(func.timeout_for("make test --verbose")).to eq(1800.seconds)
        expect(func.timeout_for("makedir foo")).to eq(120.seconds)
        expect(func.timeout_for("long_task --flag")).to be_nil
        expect(func.timeout_for("other")).to eq(120.seconds)
      end
    end
  end  end
end
