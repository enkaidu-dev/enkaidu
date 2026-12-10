require "file_utils"
require "../../spec_helper"
require "../../support/enkaidu_session_helpers"

class SkillsProbeSession < EnkaiduWiretapTestSession
  def system_message
    chat.system_message
  end

  def probe_skill_catalog
    skill_catalog
  end
end

class SkillsTestOptions < EnkaiduUniqueModelTestOptions
  def initialize(renderer : Enkaidu::SessionRenderer, yaml : String, @custom_profile : Enkaidu::Env::Profile)
    super(renderer, yaml)
  end

  def profile : Enkaidu::Env::Profile
    @custom_profile
  end
end

# Run a block with `Dir.current` set to a fresh temporary directory so that
# skills discovery under `.enkaidu/skills` is scoped to the test.
private def with_temp_current_dir(&)
  tmp = File.join(Dir.tempdir, "enkaidu_skills_spec_#{Random.rand(1_000_000)}")
  FileUtils.mkdir_p(tmp)
  prev = Dir.current
  Dir.cd(tmp) do
    begin
      yield tmp
    ensure
      Dir.cd(prev)
      FileUtils.rm_rf(tmp)
    end
  end
end

# `Runtime#initialize` constructs a plain Enkaidu::Session whose `chat`
# (and therefore its installed tools) is only reachable through a protected
# accessor. Reopen the class here to add a minimal observation seam so the
# registration specs below can assert which tools were deployed.
class Enkaidu::Session
  def probe_tool_registered?(tool_name : String) : Bool
    !chat.find_tool?(tool_name).nil?
  end
end

# Writes a skill: a directory containing a `SKILL.md` with the given
# description (a skill is always a folder with a `SKILL.md`).
private def write_skill(dir : String, description : String)
  FileUtils.mkdir_p(dir)
  File.write(File.join(dir, "SKILL.md"), "---\ndescription: #{description}\n---\nDo the thing.\n")
end

Spectator.describe "Enkaidu::Session skills behaviors" do
  include EnkaiduSessionWiretapHelpers

  describe "system_prompt <skills>" do
    it "embeds the <skills> table when a source is allowed and the catalog is non-empty" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile]
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(session.system_message).to contain("<skills>")
          expect(session.system_message).to contain("| Skill | Description |")
          expect(session.system_message).to contain("| reviewer | Reviews code changes |")
          expect(session.system_message).to contain("Use `load_skill` to load a skill by name.")
          expect(session.system_message).to contain("</skills>")
        end
      end
    end

    it "omits the <skills> section when skills are disabled (default)" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          options = SkillsTestOptions.new(renderer, "", Enkaidu::Env::Profile.new(tmp, renderer, quiet: true))
          session = SkillsProbeSession.new(renderer, options)

          # Nothing is discovered when the feature is off, even though a
          # skill exists on disk.
          expect(session.probe_skill_catalog.empty?).to be_true
          expect(session.system_message).to_not contain("<skills>")
          expect(session.system_message).to_not contain("| Skill | Description |")
        end
      end
    end

    it "omits the <skills> section when allow is empty" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: []
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(session.probe_skill_catalog.empty?).to be_true
          expect(session.system_message).to_not contain("<skills>")
        end
      end
    end

    it "discovers external skills only when the external flag is allowed" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          extra_dir = File.join(tmp, "extra_skills")
          write_skill(File.join(extra_dir, "deployer"), "Deploys applications")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [external]
              external:
                - #{extra_dir}
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(session.probe_skill_catalog["deployer"]?.try(&.description)).to eq("Deploys applications")
          expect(session.system_message).to contain("<skills>")
          expect(session.system_message).to contain("| deployer | Deploys applications |")
        end
      end
    end

    it "warns that external paths are ignored without the external flag" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          extra_dir = File.join(tmp, "extra_skills")
          write_skill(File.join(extra_dir, "deployer"), "Deploys applications")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile]
              external:
                - #{extra_dir}
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(session.probe_skill_catalog["deployer"]?).to be_nil
          expect(renderer.warnings.any? { |w| w.includes?("Ignoring `session.skills.external`") }).to be_true
        end
      end
    end

    it "warns when external is allowed but no external paths are configured" do
      with_ollama_envs do
        with_temp_current_dir do
          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [external]
          YAML
          profile = Enkaidu::Env::Profile.new(Dir.current, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(renderer.warnings.any? { |w| w.includes?("`session.skills.external` is empty") }).to be_true
        end
      end
    end

    it "warns about and ignores unknown allow flags without raising" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile, bogus]
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          session = SkillsProbeSession.new(renderer, options)

          expect(session.probe_skill_catalog["reviewer"]?).not_to be_nil
          expect(renderer.warnings.any? { |w| w.includes?("unknown `session.skills.allow` value 'bogus'") }).to be_true
        end
      end
    end

    it "prefers profile over home and home over external on duplicate names" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          home = File.join(tmp, "home")
          FileUtils.mkdir_p(File.join(home, ".enkaidu", "skills", "shared"))
          write_skill(File.join(home, ".enkaidu", "skills", "shared"), "From home")
          write_skill(File.join(tmp, ".enkaidu", "skills", "shared"), "From profile")
          write_skill(File.join(tmp, "external_skills", "shared"), "From external")

          prev_home = ENV["HOME"]?
          ENV["HOME"] = home
          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [external, home, profile]
              external:
                - #{tmp}/external_skills
          YAML
          begin
            profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
            options = SkillsTestOptions.new(renderer, yaml, profile)
            session = SkillsProbeSession.new(renderer, options)

            skill = session.probe_skill_catalog["shared"]?.not_nil!
            expect(skill.description).to eq("From profile")
            expect(skill.source).to eq(:profile)
            expect(renderer.warnings.size).to eq(2)
            expect(renderer.warnings.all? { |w| w.includes?("shadowed") }).to be_true
          ensure
            if prev = prev_home
              ENV["HOME"] = prev
            else
              ENV.delete("HOME")
            end
          end
        end
      end
    end

    it "surfaces catalog warnings and scan failures through the renderer" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          skills_dir = File.join(tmp, ".enkaidu", "skills")
          FileUtils.mkdir_p(File.join(skills_dir, "broken"))
          File.write(File.join(skills_dir, "broken", "SKILL.md"), "Just plain markdown\n")

          unreadable = File.join(tmp, "unreadable_skills")
          Dir.mkdir_p(unreadable)

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile, external]
              external:
                - #{unreadable}
          YAML
          # Make the directory unreadable *before* creating the session:
          # the catalog may already be memoized by the time the session
          # is fully constructed.
          File.chmod(unreadable, File::Permissions.new(0o000))
          begin
            profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
            options = SkillsTestOptions.new(renderer, yaml, profile)
            session = SkillsProbeSession.new(renderer, options)
            session.probe_skill_catalog # triggers the lazy load + warnings
          ensure
            File.chmod(unreadable, File::Permissions.new(0o755))
          end

          # File-level warning (malformed front-matter) is rendered.
          file_warnings = non_skill_scan_warnings(renderer.warnings)
          expect(file_warnings.size).to eq(1)
          expect(file_warnings.first.includes?("broken")).to be_true

          # Directory-level scan failure is rendered too.
          scan_warnings = renderer.warnings.select { |w|
            w.starts_with?(SKILL_SCAN_WARNING_PREFIX)
          }
          expect(scan_warnings.size).to eq(1)
          expect(scan_warnings.first.includes?(unreadable)).to be_true
        end
      end
    end
  end

  describe "Runtime registration gating" do
    it "registers the load_skill tool when skills are enabled and the catalog is non-empty" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile]
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          runtime = Enkaidu::Runtime.new(options, renderer)

          expect(runtime.session.skill_catalog.empty?).to be_false
          expect(runtime.session.probe_tool_registered?("load_skill")).to be_true
        end
      end
    end

    it "does not register the load_skill tool when skills are disabled" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          write_skill(File.join(tmp, ".enkaidu", "skills", "reviewer"), "Reviews code changes")

          renderer = EnkaiduWiretapTestRenderer.new
          options = SkillsTestOptions.new(renderer, "", Enkaidu::Env::Profile.new(tmp, renderer, quiet: true))
          runtime = Enkaidu::Runtime.new(options, renderer)

          # Disabled skills mean an empty catalog, which gates the tool.
          expect(runtime.session.skill_catalog.empty?).to be_true
          expect(runtime.session.probe_tool_registered?("load_skill")).to be_false
        end
      end
    end

    it "does not register the load_skill tool when the catalog is empty" do
      with_ollama_envs do
        with_temp_current_dir do |tmp|
          renderer = EnkaiduWiretapTestRenderer.new
          yaml = <<-YAML
          session:
            skills:
              allow: [profile]
          YAML
          profile = Enkaidu::Env::Profile.new(tmp, renderer, quiet: true)
          options = SkillsTestOptions.new(renderer, yaml, profile)
          runtime = Enkaidu::Runtime.new(options, renderer)

          expect(runtime.session.skill_catalog.empty?).to be_true
          expect(runtime.session.probe_tool_registered?("load_skill")).to be_false
          expect(renderer.warnings.any? { |w| w.includes?("no skills were discovered") }).to be_true
        end
      end
    end
  end
end