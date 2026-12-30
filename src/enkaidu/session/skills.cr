require "../env"

module Enkaidu
  class Session
    module Skills
      # The skills roots allowed by `session.skills`, in fixed precedence
      # order: profile, then home, then external (in config order). The
      # order of the `allow` list is irrelevant, so reordering it can never
      # silently change which skill wins. Misconfiguration (unknown flags,
      # `external` paths without the `external` flag, `external` allowed but
      # empty) is reported as warnings and never raises.
      private def skill_source_roots : Array(Env::SkillCatalog::SourceRoot)
        section = opts.config.session.try(&.skills)
        return [] of Env::SkillCatalog::SourceRoot if section.nil?

        allow = section.allow
        return [] of Env::SkillCatalog::SourceRoot if allow.nil? || allow.empty?

        section.unknown_allow.each do |flag|
          renderer.warning_with("Ignoring unknown `session.skills.allow` value '#{flag}'.")
        end

        warn_about_external_misconfiguration(section)

        sources = section.allow_sources
        roots = [] of Env::SkillCatalog::SourceRoot

        if sources.includes?(ProfileConfig::Session::SkillSource::Profile)
          roots << Env::SkillCatalog::SourceRoot.new(
            Path.new(Env.current_dir, Env::DOT_ENKAIDU, "skills"), :profile)
        end

        if sources.includes?(ProfileConfig::Session::SkillSource::Home)
          # An absent home skills directory is silently skipped: it is an
          # unusual setup, not a misconfiguration.
          if home = home_skills_dir
            roots << Env::SkillCatalog::SourceRoot.new(home, :home)
          end
        end

        if sources.includes?(ProfileConfig::Session::SkillSource::External)
          (section.external || [] of String).each do |dir|
            roots << Env::SkillCatalog::SourceRoot.new(expand_ext_path(dir), :external)
          end
        end

        roots
      end

      # Warnings for the two ways `external` can be misconfigured: allowed
      # with no paths, or paths present without the flag. Neither is fatal.
      private def warn_about_external_misconfiguration(section : ProfileConfig::Session::Skills)
        external = section.external || [] of String
        allowed = section.allow_sources.includes?(ProfileConfig::Session::SkillSource::External)

        if allowed && external.empty?
          renderer.warning_with("`session.skills.allow` includes `external` but `session.skills.external` is empty.")
        elsif !allowed && !external.empty?
          renderer.warning_with(
            "Ignoring `session.skills.external`: add `external` to `session.skills.allow` to use those paths."
          )
        end
      end

      # `~/.enkaidu/skills` when it exists, else nil.
      private def home_skills_dir : String?
        home = ENV["HOME"]?
        return if home.nil? || home.empty?
        dir = File.join(home, Env::DOT_ENKAIDU, "skills")
        dir if Dir.exists?(dir)
      end

      private def expand_ext_path(path : String) : String
        File.expand_path(path)
      end

      # Scan the allowed skills roots and build the skill catalog. All
      # catalog warnings (malformed skill files, shadowed duplicates) and
      # scan failures (unreadable directories, broken symlinks) are surfaced
      # through the renderer so operators can diagnose skill discovery
      # problems. The rescue around the load is a backstop for unexpected
      # IO/File errors; the catalog itself never raises for scan failures, so
      # system prompt generation never blows up. Warnings are emitted here
      # only — `skill_catalog` memoizes the result, and this is the sole
      # place a catalog is loaded per session.
      private def load_skill_catalog : Env::SkillCatalog
        roots = skill_source_roots
        catalog = begin
          Env::SkillCatalog.load(roots)
        rescue ex : IO::Error | File::Error
          renderer.warning_with("Failed to load skills catalog: #{ex.message}")
          Env::SkillCatalog.load([] of Env::SkillCatalog::SourceRoot)
        end
        catalog.warnings.each { |warning| renderer.warning_with(warning) }
        catalog.scan_failures.each { |failure| renderer.warning_with(failure) }
        allow = opts.config.session.try(&.skills).try(&.allow)
        if allow && !allow.empty? && catalog.empty? && catalog.warnings.empty? && catalog.scan_failures.empty?
          renderer.warning_with("`session.skills.allow` is configured (#{allow.join(", ")}), but no skills were discovered.")
        end
        catalog
      end

      # The memoized skill catalog for this session; empty when skills are
      # disabled (no `session.skills` section, or no allowed sources).
      def skill_catalog : Env::SkillCatalog
        @skill_catalog ||= load_skill_catalog
      end

      # Rescan the allowed skill source roots, rebuild this session's skill
      # catalog, and re-render the system prompt so the `<skills>` section
      # reflects the refreshed catalog. Newly installed skills are picked up
      # without exiting the session.
      def refresh_skill_catalog : Env::SkillCatalog
        @skill_catalog = nil
        catalog = skill_catalog
        @chat.with_system_message(system_prompt(nil))
        catalog
      end

      # The `<skills>` section of the system prompt, or nil when skills are
      # disabled or the catalog is empty.
      private def skills_system_prompt_section : String?
        return if @allow_skills == false
        catalog = skill_catalog
        if !catalog.empty?
          "\n<skills>\n#{SYSPROMPT_SKILLS}\n\n#{catalog.to_prompt_table}\n\nUse `load_skill` to load a skill by name.\n</skills>"
        end
      end
    end
  end
end
