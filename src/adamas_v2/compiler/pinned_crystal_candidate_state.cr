# Immutable values and inventory lookup used by the pure candidate expander.
module AdamasV2
  module PinnedCrystalCandidate
    enum InventoryKind
      File
      Directory
      Symlink
    end

    enum CandidatePathState
      RegularFile
      Directory
      Symlink
      BlockedAncestor
      Absent
      Unknown
    end

    enum CandidateRefusalCode
      UnsupportedSpelling
      WildcardGuardOnly
      IncompleteInventory
      SymlinkShadow
      BlockedPath
      TargetProfileUnknown
      TargetProfileMismatch
    end

    enum TargetPathState
      Absent
      PresentDirectory
      Unknown
      Blocked
    end

    struct InventoryRow
      @origin_root_id : String
      @relative_path : String
      getter kind : InventoryKind

      def initialize(origin_root_id : String, relative_path : String, @kind : InventoryKind)
        raise ArgumentError.new("origin root ID must not be empty") if origin_root_id.empty?
        raise ArgumentError.new("inventory path must be a safe relative path") unless self.class.safe_relative_path?(relative_path)

        @origin_root_id = self.class.copy_string(origin_root_id)
        @relative_path = self.class.copy_string(relative_path)
      end

      def origin_root_id : String
        self.class.copy_string(@origin_root_id)
      end

      def relative_path : String
        self.class.copy_string(@relative_path)
      end

      def self.safe_relative_path?(path : String) : Bool
        return false if path.empty? || path.starts_with?("/") || path.includes?('\\') || path.includes?('\0')
        path.split('/').all? { |part| !part.empty? && part != "." && part != ".." }
      end

      def self.copy_string(value : String) : String
        String.new(value.to_slice)
      end
    end

    # Absent is returned only for a root explicitly marked complete. No
    # filesystem or ambient path lookup is performed by this value object.
    class ImmutableCandidateStateLookup
      @complete_root_ids : Array(String)
      @entries : Hash(Tuple(String, String), InventoryKind)

      def initialize(complete_root_ids : Array(String), rows : Array(InventoryRow))
        @complete_root_ids = [] of String
        complete_root_ids.each do |root_id|
          raise ArgumentError.new("complete root ID must not be empty") if root_id.empty?
          copied = InventoryRow.copy_string(root_id)
          raise ArgumentError.new("duplicate complete root ID") if @complete_root_ids.includes?(copied)
          @complete_root_ids << copied
        end

        @entries = {} of Tuple(String, String) => InventoryKind
        rows.each do |row|
          unless @complete_root_ids.includes?(row.origin_root_id)
            raise ArgumentError.new("inventory row belongs to an unlisted root")
          end
          key = {InventoryRow.copy_string(row.origin_root_id), InventoryRow.copy_string(row.relative_path)}
          raise ArgumentError.new("duplicate inventory path") if @entries.has_key?(key)
          @entries[key] = row.kind
        end

        @entries.each do |key, _kind|
          origin_root_id, relative_path = key
          parts = relative_path.split('/')
          prefix = ""
          parts.each_with_index do |part, index|
            break if index == parts.size - 1
            prefix = prefix.empty? ? part : "#{prefix}/#{part}"
            parent_kind = @entries[{origin_root_id, prefix}]?
            unless parent_kind == InventoryKind::Directory
              raise ArgumentError.new("complete inventory row lacks an explicit directory ancestor")
            end
          end
        end
      end

      def state(origin_root_id : String, relative_path : String) : CandidatePathState
        return CandidatePathState::Unknown unless @complete_root_ids.includes?(origin_root_id)
        return CandidatePathState::Unknown unless InventoryRow.safe_relative_path?(relative_path)

        parts = relative_path.split('/')
        prefix = ""
        parts.each_with_index do |part, index|
          prefix = prefix.empty? ? part : "#{prefix}/#{part}"
          leaf = index == parts.size - 1
          kind = @entries[{origin_root_id, prefix}]?
          return CandidatePathState::Absent unless kind

          case kind
          when InventoryKind::File
            return leaf ? CandidatePathState::RegularFile : CandidatePathState::BlockedAncestor
          when InventoryKind::Directory
            return CandidatePathState::Directory if leaf
          when InventoryKind::Symlink
            return leaf ? CandidatePathState::Symlink : CandidatePathState::BlockedAncestor
          end
        end

        CandidatePathState::Unknown
      end
    end

    struct SearchRoot
      @search_root_id : String
      @origin_root_id : String
      @origin_prefix : String

      def initialize(search_root_id : String, origin_root_id : String, origin_prefix : String = "")
        raise ArgumentError.new("search root ID must not be empty") if search_root_id.empty?
        raise ArgumentError.new("origin root ID must not be empty") if origin_root_id.empty?
        unless origin_prefix.empty? || InventoryRow.safe_relative_path?(origin_prefix)
          raise ArgumentError.new("origin prefix must be a safe relative path")
        end

        @search_root_id = InventoryRow.copy_string(search_root_id)
        @origin_root_id = InventoryRow.copy_string(origin_root_id)
        @origin_prefix = InventoryRow.copy_string(origin_prefix)
      end

      def search_root_id : String
        InventoryRow.copy_string(@search_root_id)
      end

      def origin_root_id : String
        InventoryRow.copy_string(@origin_root_id)
      end

      def origin_prefix : String
        InventoryRow.copy_string(@origin_prefix)
      end
    end

    # Containers return copies, so call sites cannot mutate a vector after it
    # is used to determine candidate ordering.
    struct SearchRootVector
      @roots : Array(SearchRoot)

      def initialize(roots : Array(SearchRoot))
        @roots = roots.dup
      end

      def size : Int32
        @roots.size
      end

      def [](index : Int) : SearchRoot
        @roots[index]
      end

      def to_a : Array(SearchRoot)
        @roots.dup
      end
    end

    struct TargetRootCandidate
      @base_search_root_id : String
      @origin_relative_path : String
      getter state : TargetPathState

      def initialize(base_search_root_id : String, origin_relative_path : String, @state : TargetPathState)
        raise ArgumentError.new("base search root ID must not be empty") if base_search_root_id.empty?
        unless origin_relative_path.empty? || InventoryRow.safe_relative_path?(origin_relative_path)
          raise ArgumentError.new("target root path must be safe and relative to its physical origin")
        end

        @base_search_root_id = InventoryRow.copy_string(base_search_root_id)
        @origin_relative_path = InventoryRow.copy_string(origin_relative_path)
      end

      def base_search_root_id : String
        InventoryRow.copy_string(@base_search_root_id)
      end

      def origin_relative_path : String
        InventoryRow.copy_string(@origin_relative_path)
      end
    end

    struct TargetRootVector
      @candidates : Array(TargetRootCandidate)

      def initialize(candidates : Array(TargetRootCandidate))
        @candidates = candidates.dup
      end

      def size : Int32
        @candidates.size
      end

      def [](index : Int) : TargetRootCandidate
        @candidates[index]
      end
    end
  end
end
