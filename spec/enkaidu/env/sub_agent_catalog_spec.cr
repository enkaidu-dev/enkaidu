require "spec"
require "file_utils"
require "../../../src/enkaidu/env/sub_agent_catalog"

private def with_temp_dir(&)
  dir = File.tempname("sub_agent_catalog_spec")
  Dir.mkdir_p(dir)
  begin
    yield dir
  ensure
    FileUtils.rm_rf(dir)
  end
end

describe Enkaidu::Env::SubAgentCatalog do
  describe ".load" do
    it "returns an empty catalog when the directory does not exist" do
      catalog = Enkaidu::Env::SubAgentCatalog.load("/nonexistent/path/to/subagents")
      catalog.empty?.should be_true
      catalog.warnings.should be_empty
    end

    it "loads valid sub-agent markdown files with all fields and with only required fields" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "researcher.md"), <<-MD)
        ---
        name: researcher
        description: Searches and synthesizes codebase information
        model: claude-sonnet-4-20250514
        toolsets:
          - filesystem
          - name: search
            select:
              - find
              - search
        mcp_servers:
          - github
          - docs
        system_prompt: You are a focused researcher.
        ---
        # Researcher Guidance

        Read files carefully before answering.
        MD

        File.write(File.join(dir, "helper.md"), <<-MD)
        ---
        description: General purpose helper
        ---
        Help with tasks.
        MD

        catalog = Enkaidu::Env::SubAgentCatalog.load(dir)
        catalog.empty?.should be_false
        catalog.warnings.should be_empty

        researcher = catalog["researcher"]?
        researcher.should_not be_nil
        r = researcher.not_nil!
        r.name.should eq("researcher")
        r.description.should eq("Searches and synthesizes codebase information")
        r.model.should eq("claude-sonnet-4-20250514")
        r.toolsets.should eq(["filesystem", {name: "search", select: ["find", "search"]}] of Enkaidu::Env::SubAgentDefinition::ToolsetSpec)
        r.mcp_servers.should eq(["github", "docs"])
        r.system_prompt.should eq("You are a focused researcher.")
        r.guidance.strip.should eq("# Researcher Guidance\n\nRead files carefully before answering.")

        helper = catalog["helper"]?
        helper.should_not be_nil
        h = helper.not_nil!
        h.name.should eq("helper")
        h.description.should eq("General purpose helper")
        h.model.should be_nil
        h.toolsets.should be_nil
        h.mcp_servers.should be_nil
        h.system_prompt.should be_nil
        h.guidance.strip.should eq("Help with tasks.")

        catalog["missing"]?.should be_nil
      end
    end

    it "records malformed front-matter or missing description in warnings without crashing" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "no_frontmatter.md"), "Just plain markdown\n")
        File.write(File.join(dir, "missing_desc.md"), <<-MD)
        ---
        name: incomplete
        ---
        No description here.
        MD
        File.write(File.join(dir, "valid.md"), <<-MD)
        ---
        description: Valid agent
        ---
        Body.
        MD

        catalog = Enkaidu::Env::SubAgentCatalog.load(dir)
        catalog.warnings.size.should eq(2)
        catalog.warnings.any?(&.includes?("no_frontmatter.md")).should be_true
        catalog.warnings.any?(&.includes?("missing_desc.md")).should be_true

        catalog["valid"]?.should_not be_nil
        catalog["incomplete"]?.should be_nil
        catalog.map(&.name).should eq(["valid"])
      end
    end
  end

  describe "#to_prompt_xml" do
    it "returns empty string for an empty catalog" do
      catalog = Enkaidu::Env::SubAgentCatalog.new
      catalog.to_prompt_xml.should eq("")
    end

    it "formats subagents with name and description" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "alpha.md"), <<-MD)
        ---
        description: First agent
        ---
        Alpha body.
        MD

        catalog = Enkaidu::Env::SubAgentCatalog.load(dir)
        expected = <<-XML
        <subagents>
          <subagent name="alpha">
            <description>First agent</description>
          </subagent>
        </subagents>
        XML
        catalog.to_prompt_xml.should eq(expected)
      end
    end
  end

  describe "allow_global_state and allow_shell_commands" do
    it "parses optional boolean flags from frontmatter" do
      with_temp_dir do |dir|
        File.write(File.join(dir, "enabled.md"), <<-MD)
        ---
        description: Enabled agent
        allow_global_state: true
        allow_shell_commands: true
        ---
        Body.
        MD

        File.write(File.join(dir, "disabled.md"), <<-MD)
        ---
        description: Disabled agent
        allow_global_state: false
        allow_shell_commands: false
        ---
        Body.
        MD

        File.write(File.join(dir, "default.md"), <<-MD)
        ---
        description: Default agent
        ---
        Body.
        MD

        catalog = Enkaidu::Env::SubAgentCatalog.load(dir)
        catalog["enabled"]?.not_nil!.allow_global_state.should be_true
        catalog["enabled"]?.not_nil!.allow_shell_commands.should be_true
        catalog["disabled"]?.not_nil!.allow_global_state.should be_false
        catalog["disabled"]?.not_nil!.allow_shell_commands.should be_false
        catalog["default"]?.not_nil!.allow_global_state.should be_nil
        catalog["default"]?.not_nil!.allow_shell_commands.should be_nil
      end
    end
  end
end
