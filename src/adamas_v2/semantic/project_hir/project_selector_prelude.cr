module AdamasV2
  # The locked default prelude supplies instance members before any project
  # declaration is visited. A bare concrete struct's definitions and parent
  # chain, plus root macros, were captured by the Crystal pin.
  # Refresh the catalog when the authority or profile changes.
  private module ProjectSelectorPrelude
    AUTHORITY = "65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0"
    RESERVED  = {
      "!=", "!~", "==", "===", "=~", "class", "crystal_type_id", "debugger",
      "dup", "hash", "in?", "initialize", "inspect", "itself", "not_nil!",
      "p!", "pp!", "pretty_inspect", "pretty_print", "record", "spawn",
      "tap", "to_s", "try", "unsafe_as",
    }

    def self.supports?(environment : PinnedCrystalSourceEnvironment) : Bool
      environment.profile.authority_sha256 == AUTHORITY
    end

    def self.reserved?(name : String) : Bool
      RESERVED.includes?(name)
    end
  end
end
