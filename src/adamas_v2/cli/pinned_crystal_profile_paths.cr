module AdamasV2
  # Explicit filesystem locations for the product-locked pinned Crystal source
  # profile. Construction is inert; loading always returns the environment or
  # the loader's typed refusal.
  struct PinnedCrystalProfilePaths
    getter authority_path : String
    getter pin_src_root : String
    getter pin_lib_root : String

    def initialize(@authority_path : String, @pin_src_root : String, @pin_lib_root : String)
    end

    def load(target : String) : PinnedCrystalSourceEnvironment | PinnedProfileRefusal
      PinnedCrystalSourceEnvironment.load(@authority_path, target, @pin_src_root, @pin_lib_root)
    end
  end
end
