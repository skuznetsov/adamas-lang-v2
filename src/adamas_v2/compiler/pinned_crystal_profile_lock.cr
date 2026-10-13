module AdamasV2
  # Product-owned trust anchor for one reviewed local Crystal source profile.
  # The code-owned digest locks the authority bytes; the authority status field
  # is checked as data and never supplies trust. Callers may configure root
  # locations, never authority rows, inventory digests, or completeness.
  module PinnedCrystalProfileLock
    extend self

    AUTHORITY_SHA256 = "65476cf9ba0e191bd13540b7c6ee94373e98d08c15b0494211d6c111374f19f0"
    AUTHORITY_SCHEMA = "adamas-v2-pinned-source-authority/v1"
    AUTHORITY_STATUS = "measured_inventory_pending_independent_review"

    CRYSTAL_VERSION       = "1.21.1"
    CRYSTAL_COMMIT        = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
    CRYSTAL_TREE          = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
    CRYSTAL_ARCHIVE_URL   = "https://codeload.github.com/crystal-lang/crystal/tar.gz/73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
    CRYSTAL_ARCHIVE_BYTES = 4_232_663_i64
    SOURCE_TREE_KIND      = "prepare_oracle_sorted_extracted_source_inventory_v1"
    SOURCE_TREE_SHA256    = "d95e6e459d8d93fa75db3909abf8971c93ed6357a08dbc16a614ff919e9bac28"

    TARGET              = "aarch64-apple-darwin25.6.0"
    ARCHITECTURE        = "aarch64"
    CRYSTAL_OS          = "darwin"
    CRYSTAL_PATH_SHA256 = "3993cdd3d0d0a28b80aa5e6ad1dc2cd66e061e5517931b1722d2a3680d2c7040"

    ORACLE_EVIDENCE_SHA256    = "76cebc537d22fcbd4bf90c02100dfbe857fc1d63a73dee0e6a5c9494c4aa2412"
    ORACLE_MANIFEST_SHA256    = "daa014fa2f20b10327444b59164c996cee8356267b86aa34572d8d58bf5e1701"
    TOOLCHAIN_MANIFEST_SHA256 = "a50eee00179e80adbf5e1c7d5d584f1fb5d6d5d5cd4e11a82e0ff7620f60223a"

    PIN_SRC_INVENTORY_SHA256 = "9a3ca1d9cd67d463cc326abfbec4a827cf4b90a6e317614e489a24ba817f9fcd"
    PIN_SRC_ENTRY_COUNT      = 1_935
    PIN_LIB_INVENTORY_SHA256 = "8b612b7e30dcf63b90f6d755ed4733bdc26fef934739a21abe0147eb36cce7f4"
    PIN_LIB_ENTRY_COUNT      = 126

    PIN_SRC_RELATIVE_ROOT     = "src"
    PIN_LIB_RELATIVE_ROOT     = "lib"
    PIN_SRC_TARGET_PATH       = "src/lib_c/aarch64-darwin"
    PIN_LIB_TARGET_PATH       = "lib/lib_c/aarch64-darwin"
    PIN_SRC_TARGET_RELATIVE   = "lib_c/aarch64-darwin"
    PIN_LIB_TARGET_RELATIVE   = "lib_c/aarch64-darwin"
    AUTHORITY_MAX_BYTES       = 512 * 1024
    SELECTED_SOURCE_MAX_BYTES = 16 * 1024 * 1024

    def self.authority_bindings : Hash(String, String)
      {
        "crystal_path_sha256"       => CRYSTAL_PATH_SHA256,
        "oracle_evidence_sha256"    => ORACLE_EVIDENCE_SHA256,
        "oracle_manifest_sha256"    => ORACLE_MANIFEST_SHA256,
        "source_archive_sha256"     => "93a628891ec19e3f8055940910be1903fd89097b31a847bf672751241fdc6b57",
        "source_tree_sha256"        => SOURCE_TREE_SHA256,
        "toolchain_manifest_sha256" => TOOLCHAIN_MANIFEST_SHA256,
      }
    end

    def self.root_identity(root_id : String) : Tuple(String, String, Int32)
      case root_id
      when "pin-src"
        {PIN_SRC_RELATIVE_ROOT, PIN_SRC_INVENTORY_SHA256, PIN_SRC_ENTRY_COUNT}
      when "pin-lib"
        {PIN_LIB_RELATIVE_ROOT, PIN_LIB_INVENTORY_SHA256, PIN_LIB_ENTRY_COUNT}
      else
        raise ArgumentError.new("unknown locked root ID")
      end
    end
  end
end
