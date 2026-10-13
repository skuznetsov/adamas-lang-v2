require "digest/sha256"
require "json"
require "set"
require "./pinned_crystal_profile_lock"
require "./pinned_crystal_profile_types"

module AdamasV2
  module PinnedCrystalProfile
    enum EntryKind
      File
      Directory
      Symlink
    end

    class AuthorityEntry
      @path : String
      getter kind : EntryKind
      getter byte_count : Int64?
      @sha256 : String?
      @symlink_target : String?

      def initialize(@path : String, @kind : EntryKind, @byte_count : Int64?, @sha256 : String?, @symlink_target : String?)
        @path = String.new(@path.to_slice)
        @sha256 = @sha256.try { |value| String.new(value.to_slice) }
        @symlink_target = @symlink_target.try { |value| String.new(value.to_slice) }
      end

      def path : String
        String.new(@path.to_slice)
      end

      def sha256 : String?
        @sha256.try { |value| String.new(value.to_slice) }
      end

      def symlink_target : String?
        @symlink_target.try { |value| String.new(value.to_slice) }
      end
    end

    class AuthorityRoot
      @id : String
      @relative_root : String
      @inventory_sha256 : String
      @entries : Array(AuthorityEntry)

      def initialize(@id : String, @relative_root : String, @inventory_sha256 : String, entries : Array(AuthorityEntry))
        @id = String.new(@id.to_slice)
        @relative_root = String.new(@relative_root.to_slice)
        @inventory_sha256 = String.new(@inventory_sha256.to_slice)
        @entries = entries.dup
      end

      def id : String
        String.new(@id.to_slice)
      end

      def relative_root : String
        String.new(@relative_root.to_slice)
      end

      def inventory_sha256 : String
        String.new(@inventory_sha256.to_slice)
      end

      def entries : Array(AuthorityEntry)
        @entries.dup
      end
    end

    class AuthorityDocument
      getter sha256 : String
      getter target : String
      getter crystal_path_sha256 : String
      getter pin_src : AuthorityRoot
      getter pin_lib : AuthorityRoot

      def initialize(@sha256 : String, @target : String, @crystal_path_sha256 : String, @pin_src : AuthorityRoot, @pin_lib : AuthorityRoot)
      end
    end

    private class DecodeFailure < Exception
      getter code : PinnedProfileRefusalCode
      getter detail : String

      def initialize(@code : PinnedProfileRefusalCode, @detail : String)
      end
    end

    # Decoder for exactly one product-locked authority schema. A PullParser
    # pass rejects duplicate decoded keys before JSON::Any is used, because a
    # generic object parse can otherwise erase the evidence of a duplicate.
    module AuthorityDecoder
      extend self

      MAX_BYTES   = PinnedCrystalProfileLock::AUTHORITY_MAX_BYTES
      MAX_NESTING = 32

      AUTHORITY_KEYS = ["schema", "authority_status", "authority_bindings", "pin", "profile", "roots"]
      BINDING_KEYS   = ["oracle_manifest_sha256", "oracle_evidence_sha256", "source_archive_sha256", "source_tree_sha256", "toolchain_manifest_sha256", "crystal_path_sha256"]
      PIN_KEYS       = ["version", "commit", "repository_tree", "archive_url", "archive_bytes", "archive_sha256", "source_tree_sha256", "source_tree_digest_kind"]
      PROFILE_KEYS   = ["target", "architecture", "crystal_os", "crystal_path_sha256", "base_root_order", "target_path_candidates", "effective_search_order"]
      ROOT_KEYS      = ["id", "path_relative", "origin_kind", "state", "inventory_sha256", "entries"]

      def decode(bytes : Bytes) : AuthorityDocument | PinnedProfileRefusal
        if bytes.size > MAX_BYTES
          return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityTooLarge, "authority bytes exceed the fixed input cap")
        end

        source = String.new(bytes)
        unless source.valid_encoding?
          return PinnedProfileRefusal.new(PinnedProfileRefusalCode::MalformedAuthority, "authority is not valid UTF-8")
        end

        strict = JSON::PullParser.new(source)
        strict.max_nesting = MAX_NESTING
        scan_value(strict, 0)
        unless strict.kind.eof?
          return PinnedProfileRefusal.new(PinnedProfileRefusalCode::MalformedAuthority, "authority has trailing JSON input")
        end

        value = JSON.parse(source)
        root = object(value, AUTHORITY_KEYS, "authority")
        require_string(root, "schema", PinnedCrystalProfileLock::AUTHORITY_SCHEMA, "authority")
        require_string(root, "authority_status", PinnedCrystalProfileLock::AUTHORITY_STATUS, "authority")

        bindings = object(root["authority_bindings"], BINDING_KEYS, "authority_bindings")
        PinnedCrystalProfileLock.authority_bindings.each do |name, expected|
          require_string(bindings, name, expected, "authority_bindings")
        end

        pin = object(root["pin"], PIN_KEYS, "pin")
        require_string(pin, "version", PinnedCrystalProfileLock::CRYSTAL_VERSION, "pin")
        require_string(pin, "commit", PinnedCrystalProfileLock::CRYSTAL_COMMIT, "pin")
        require_string(pin, "repository_tree", PinnedCrystalProfileLock::CRYSTAL_TREE, "pin")
        require_string(pin, "archive_url", PinnedCrystalProfileLock::CRYSTAL_ARCHIVE_URL, "pin")
        require_int(pin, "archive_bytes", PinnedCrystalProfileLock::CRYSTAL_ARCHIVE_BYTES, "pin")
        require_string(pin, "archive_sha256", PinnedCrystalProfileLock.authority_bindings["source_archive_sha256"], "pin")
        require_string(pin, "source_tree_sha256", PinnedCrystalProfileLock::SOURCE_TREE_SHA256, "pin")
        require_string(pin, "source_tree_digest_kind", PinnedCrystalProfileLock::SOURCE_TREE_KIND, "pin")

        profile = object(root["profile"], PROFILE_KEYS, "profile")
        target = string(profile, "target", "profile")
        unless target == PinnedCrystalProfileLock::TARGET
          fail_with(PinnedProfileRefusalCode::TargetMismatch, "profile target is outside the reviewed lock")
        end
        require_string(profile, "architecture", PinnedCrystalProfileLock::ARCHITECTURE, "profile")
        require_string(profile, "crystal_os", PinnedCrystalProfileLock::CRYSTAL_OS, "profile")
        require_string(profile, "crystal_path_sha256", PinnedCrystalProfileLock::CRYSTAL_PATH_SHA256, "profile")

        base_order = strings(profile["base_root_order"], "profile.base_root_order")
        unless base_order == ["pin-lib", "pin-src"]
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "base search-root order differs from the lock")
        end
        target_rows = profile["target_path_candidates"].as_a
        unless target_rows.size == 2
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "target candidate count differs from the lock")
        end
        expected_target_rows = [
          {"base_root_id" => "pin-lib", "path_relative" => PinnedCrystalProfileLock::PIN_LIB_TARGET_PATH, "state" => "absent"},
          {"base_root_id" => "pin-src", "path_relative" => PinnedCrystalProfileLock::PIN_SRC_TARGET_PATH, "state" => "present"},
        ]
        target_rows.each_with_index do |target_value, index|
          row = object(target_value, ["base_root_id", "path_relative", "state"], "profile.target_path_candidates[#{index}]")
          expected = expected_target_rows[index]
          expected.each do |name, value|
            require_string(row, name, value, "profile.target_path_candidates[#{index}]")
          end
        end
        effective = strings(profile["effective_search_order"], "profile.effective_search_order")
        unless effective == ["pin-lib", "pin-src", "target-lib-c:pin-src"]
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "effective search-root order differs from the lock")
        end

        roots = root_values(root["roots"])
        unless roots.size == 2 && roots[0].id == "pin-src" && roots[1].id == "pin-lib"
          fail_with(PinnedProfileRefusalCode::RootMismatch, "authority roots are not in the locked order")
        end
        validate_root!(roots[0], "pin-src")
        validate_root!(roots[1], "pin-lib")

        AuthorityDocument.new(Digest::SHA256.hexdigest(bytes), target, PinnedCrystalProfileLock::CRYSTAL_PATH_SHA256, roots[0], roots[1])
      rescue ex : DecodeFailure
        PinnedProfileRefusal.new(ex.code, ex.detail)
      rescue ex : JSON::Error | TypeCastError | KeyError | ArgumentError | OverflowError
        PinnedProfileRefusal.new(PinnedProfileRefusalCode::MalformedAuthority, "authority decoding or structural validation failed")
      end

      private def scan_value(parser : JSON::PullParser, depth : Int32) : Nil
        if depth > MAX_NESTING
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "authority nesting exceeds the fixed parser limit")
        end

        case parser.kind
        when JSON::PullParser::Kind::BeginObject
          parser.read_begin_object
          seen = Set(String).new
          until parser.kind.end_object?
            key = parser.read_object_key
            unless seen.add?(key)
              fail_with(PinnedProfileRefusalCode::DuplicateAuthorityKey, "authority contains a duplicate decoded object key")
            end
            scan_value(parser, depth + 1)
          end
          parser.read_end_object
        when JSON::PullParser::Kind::BeginArray
          parser.read_array { scan_value(parser, depth + 1) }
        when JSON::PullParser::Kind::String
          parser.read_string
        when JSON::PullParser::Kind::Int
          parser.read_int
        when JSON::PullParser::Kind::Float
          parser.read_float
        when JSON::PullParser::Kind::Bool
          parser.read_bool
        when JSON::PullParser::Kind::Null
          parser.read_null
        else
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "unexpected token while scanning authority")
        end
      end

      private def object(value : JSON::Any, allowed : Array(String), subject : String) : Hash(String, JSON::Any)
        fields = value.as_h
        expected = allowed.to_set
        fields.each_key do |key|
          unless expected.includes?(key)
            fail_with(PinnedProfileRefusalCode::UnknownAuthorityKey, "unknown key in #{subject}")
          end
        end
        allowed.each do |key|
          unless fields.has_key?(key)
            fail_with(PinnedProfileRefusalCode::MalformedAuthority, "missing key in #{subject}")
          end
        end
        fields
      end

      private def require_string(fields : Hash(String, JSON::Any), key : String, expected : String, subject : String) : Nil
        unless fields[key].as_s == expected
          fail_with(PinnedProfileRefusalCode::AuthorityBindingMismatch, "locked field mismatch at #{subject}.#{key}")
        end
      end

      private def require_int(fields : Hash(String, JSON::Any), key : String, expected : Int64, subject : String) : Nil
        unless fields[key].as_i == expected
          fail_with(PinnedProfileRefusalCode::AuthorityBindingMismatch, "locked integer mismatch at #{subject}.#{key}")
        end
      end

      private def string(fields : Hash(String, JSON::Any), key : String, subject : String) : String
        fields[key].as_s
      rescue ex : TypeCastError
        fail_with(PinnedProfileRefusalCode::MalformedAuthority, "expected string at #{subject}.#{key}")
      end

      private def strings(value : JSON::Any, subject : String) : Array(String)
        value.as_a.map do |item|
          item.as_s
        rescue ex : TypeCastError
          fail_with(PinnedProfileRefusalCode::MalformedAuthority, "expected string array at #{subject}")
        end
      end

      private def root_values(value : JSON::Any) : Array(AuthorityRoot)
        rows = value.as_a
        unless rows.size == 2
          fail_with(PinnedProfileRefusalCode::RootMismatch, "authority must contain exactly two roots")
        end

        rows.map_with_index do |root_value, index|
          subject = "roots[#{index}]"
          row = object(root_value, ROOT_KEYS, subject)
          id = row["id"].as_s
          relative_root = row["path_relative"].as_s
          expected_id, expected_digest, expected_count = PinnedCrystalProfileLock.root_identity(id)
          unless relative_root == expected_id && row["origin_kind"].as_s == "pinned_archive_inventory" && row["state"].as_s == "present"
            fail_with(PinnedProfileRefusalCode::RootMismatch, "root identity or state mismatch at #{subject}")
          end
          digest = row["inventory_sha256"].as_s
          unless digest == expected_digest
            fail_with(PinnedProfileRefusalCode::InventoryMismatch, "root inventory digest differs from the lock at #{subject}")
          end

          entries = entry_values(row["entries"], subject)
          unless entries.size == expected_count
            fail_with(PinnedProfileRefusalCode::InventoryMismatch, "root entry count differs from the lock at #{subject}")
          end
          unless canonical_inventory_sha256(entries) == digest
            fail_with(PinnedProfileRefusalCode::InventoryMismatch, "canonical root inventory digest mismatch at #{subject}")
          end

          AuthorityRoot.new(id, relative_root, digest, entries)
        end
      end

      private def entry_values(value : JSON::Any, subject : String) : Array(AuthorityEntry)
        prior_path = ""
        value.as_a.map_with_index do |entry_value, index|
          entry_subject = "#{subject}.entries[#{index}]"
          fields = entry_value.as_h
          kind_string = fields["kind"].as_s
          expected_keys = case kind_string
                          when "file"      then ["bytes", "kind", "path", "sha256"]
                          when "directory" then ["kind", "path"]
                          when "symlink"   then ["kind", "path", "target"]
                          else
                            fail_with(PinnedProfileRefusalCode::MalformedAuthority, "unknown entry kind at #{entry_subject}")
                          end
          object(entry_value, expected_keys, entry_subject)
          path = fields["path"].as_s
          unless safe_relative_path?(path)
            fail_with(PinnedProfileRefusalCode::MalformedAuthority, "unsafe inventory path at #{entry_subject}")
          end
          if index > 0 && prior_path >= path
            fail_with(PinnedProfileRefusalCode::InventoryMismatch, "inventory paths are unsorted or duplicated at #{entry_subject}")
          end
          prior_path = path

          case kind_string
          when "file"
            byte_count = fields["bytes"].as_i
            sha = fields["sha256"].as_s
            unless byte_count >= 0 && sha256_spelling?(sha)
              fail_with(PinnedProfileRefusalCode::MalformedAuthority, "invalid file fact at #{entry_subject}")
            end
            AuthorityEntry.new(path, EntryKind::File, byte_count, sha, nil)
          when "directory"
            AuthorityEntry.new(path, EntryKind::Directory, nil, nil, nil)
          else
            target = fields["target"].as_s
            unless safe_symlink_target?(subject_root(subject), path, target)
              fail_with(PinnedProfileRefusalCode::MalformedAuthority, "unsafe symlink target at #{entry_subject}")
            end
            AuthorityEntry.new(path, EntryKind::Symlink, nil, nil, target)
          end
        end
      end

      # The root ID is supplied by the containing `roots[n]` path for symlink
      # validation. Safety is checked independently of the current inventory
      # contents so a later locked authority cannot add an escaping link.
      private def subject_root(subject : String) : String
        subject.starts_with?("roots[0]") ? PinnedCrystalProfileLock::PIN_SRC_RELATIVE_ROOT : PinnedCrystalProfileLock::PIN_LIB_RELATIVE_ROOT
      end

      private def canonical_inventory_sha256(entries : Array(AuthorityEntry)) : String
        json = JSON.build do |builder|
          builder.array do
            entries.each do |entry|
              builder.object do
                case entry.kind
                when EntryKind::File
                  builder.field("bytes", entry.byte_count.not_nil!)
                  builder.field("kind", "file")
                  builder.field("path", entry.path)
                  builder.field("sha256", entry.sha256.not_nil!)
                when EntryKind::Directory
                  builder.field("kind", "directory")
                  builder.field("path", entry.path)
                when EntryKind::Symlink
                  builder.field("kind", "symlink")
                  builder.field("path", entry.path)
                  builder.field("target", entry.symlink_target.not_nil!)
                end
              end
            end
          end
        end
        Digest::SHA256.hexdigest(json)
      end

      private def safe_relative_path?(path : String) : Bool
        return false if path.empty? || path.starts_with?("/") || path.includes?('\\') || path.includes?('\0')
        path.split('/').all? { |part| !part.empty? && part != "." && part != ".." }
      end

      private def safe_symlink_target?(root_relative : String, path : String, target : String) : Bool
        return false if target.empty? || target.starts_with?("/") || target.includes?('\\') || target.includes?('\0')
        stack = ("#{root_relative}/#{path}".split('/')[0...-1]).dup
        target.split('/').each do |part|
          next if part.empty? || part == "."
          if part == ".."
            return false if stack.empty?
            stack.pop
          else
            stack << part
          end
        end
        stack.first? == root_relative.split('/').first?
      end

      private def sha256_spelling?(value : String) : Bool
        value.bytesize == 64 && value.each_byte.all? do |byte|
          (byte >= 0x30_u8 && byte <= 0x39_u8) || (byte >= 0x61_u8 && byte <= 0x66_u8)
        end
      end

      private def fail_with(code : PinnedProfileRefusalCode, detail : String) : NoReturn
        raise DecodeFailure.new(code, detail)
      end

      private def validate_root!(root : AuthorityRoot, expected_id : String) : Nil
        unless root.id == expected_id
          fail_with(PinnedProfileRefusalCode::RootMismatch, "root ID/order mismatch")
        end
      end
    end
  end
end
