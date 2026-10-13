# Pure port of pinned CrystalPath literal candidate expansion and ordering.
require "./pinned_crystal_candidate_state"

module AdamasV2
  module PinnedCrystalCandidate
    struct CandidateMatch
      @search_root_id : String
      @origin_root_id : String
      @origin_relative_path : String
      getter expansion_ordinal : Int32

      def initialize(search_root_id : String, origin_root_id : String, origin_relative_path : String, @expansion_ordinal : Int32)
        @search_root_id = InventoryRow.copy_string(search_root_id)
        @origin_root_id = InventoryRow.copy_string(origin_root_id)
        @origin_relative_path = InventoryRow.copy_string(origin_relative_path)
      end

      def search_root_id : String
        InventoryRow.copy_string(@search_root_id)
      end

      def origin_root_id : String
        InventoryRow.copy_string(@origin_root_id)
      end

      def origin_relative_path : String
        InventoryRow.copy_string(@origin_relative_path)
      end
    end

    struct CandidateNotFound
    end

    struct CandidateRefusal
      getter code : CandidateRefusalCode
      @search_root_id : String
      @origin_root_id : String
      @origin_relative_path : String

      def initialize(@code : CandidateRefusalCode, search_root_id : String = "", origin_root_id : String = "", origin_relative_path : String = "")
        @search_root_id = InventoryRow.copy_string(search_root_id)
        @origin_root_id = InventoryRow.copy_string(origin_root_id)
        @origin_relative_path = InventoryRow.copy_string(origin_relative_path)
      end

      def search_root_id : String
        InventoryRow.copy_string(@search_root_id)
      end

      def origin_root_id : String
        InventoryRow.copy_string(@origin_root_id)
      end

      def origin_relative_path : String
        InventoryRow.copy_string(@origin_relative_path)
      end
    end

    alias CandidateResolution = CandidateMatch | CandidateNotFound | CandidateRefusal
    alias RootVectorResult = SearchRootVector | CandidateRefusal

    module CrystalPathExpansion
      extend self

      # Ports the non-wildcard bare-literal branch of CrystalPath.each_file_expansion.
      # Paths returned here are relative to a single search root.
      def candidates(literal : String) : Array(String) | CandidateRefusal
        if literal.includes?('*')
          return CandidateRefusal.new(CandidateRefusalCode::WildcardGuardOnly)
        end
        return CandidateRefusal.new(CandidateRefusalCode::UnsupportedSpelling) unless supported_literal?(literal)

        relative_filename = literal
        paths = [ensure_suffix(relative_filename)]
        shard_name, _, shard_path = literal.partition("/")

        if !shard_path.empty?
          shard_src = "#{shard_name}/src"
          shard_path_stem = remove_cr_suffix(shard_path)
          paths << "#{shard_src}/#{shard_path_stem}.cr"
          paths << "#{shard_src}/#{shard_name}/#{shard_path_stem}.cr"

          basename = remove_cr_suffix(last_segment(relative_filename))
          paths << "#{relative_filename}/#{basename}.cr"
          paths << "#{shard_src}/#{shard_path}/#{shard_path_stem}.cr"
          paths << "#{shard_src}/#{shard_name}/#{shard_path}/#{shard_path_stem}.cr"
        else
          basename = remove_cr_suffix(last_segment(relative_filename))
          paths << "#{relative_filename}/#{basename}.cr"
          paths << "#{relative_filename}/src/#{basename}.cr"
        end

        paths
      end

      private def supported_literal?(literal : String) : Bool
        return false if literal.empty? || literal.includes?('\\') || literal.includes?('\0')
        return false if literal.starts_with?(".") || literal.starts_with?("/") || literal.starts_with?("~")
        literal.split('/').all? { |part| !part.empty? && part != "." && part != ".." }
      end

      private def ensure_suffix(path : String) : String
        path.ends_with?(".cr") ? path : "#{path}.cr"
      end

      private def remove_cr_suffix(path : String) : String
        path.ends_with?(".cr") ? path.rchop(".cr") : path
      end

      private def last_segment(path : String) : String
        path.split('/').last
      end
    end

    module CandidateResolver
      extend self

      # Applies CrystalPath#add_target_path's first-present, once-only rule.
      # Target paths arrive normalized relative to their physical origin root.
      def append_target_root_once(
        base_roots : SearchRootVector,
        candidates : TargetRootVector,
      ) : RootVectorResult
        return CandidateRefusal.new(CandidateRefusalCode::TargetProfileMismatch) unless base_roots.size == candidates.size

        roots = base_roots.to_a
        roots.each_with_index do |base, index|
          candidate = candidates[index]
          unless candidate.base_search_root_id == base.search_root_id
            return CandidateRefusal.new(CandidateRefusalCode::TargetProfileMismatch)
          end
        end

        roots.each_with_index do |base, index|
          candidate = candidates[index]
          case candidate.state
          when TargetPathState::Absent
            next
          when TargetPathState::Unknown
            return CandidateRefusal.new(CandidateRefusalCode::TargetProfileUnknown, base.search_root_id, base.origin_root_id, candidate.origin_relative_path)
          when TargetPathState::Blocked
            return CandidateRefusal.new(CandidateRefusalCode::BlockedPath, base.search_root_id, base.origin_root_id, candidate.origin_relative_path)
          when TargetPathState::PresentDirectory
            target = SearchRoot.new("target-lib-c:#{base.origin_root_id}", base.origin_root_id, candidate.origin_relative_path)
            already_present = roots.any? do |existing|
              existing.origin_root_id == target.origin_root_id && existing.origin_prefix == target.origin_prefix
            end
            roots << target unless already_present
            return SearchRootVector.new(roots)
          end
        end

        SearchRootVector.new(roots)
      end

      # For each root, exhaust every expansion in the exact pinned order before
      # moving to the next root. No filesystem call or fallback exists here.
      def resolve(
        literal : String,
        roots : SearchRootVector,
        lookup : ImmutableCandidateStateLookup,
      ) : CandidateResolution
        expanded = CrystalPathExpansion.candidates(literal)
        return expanded if expanded.is_a?(CandidateRefusal)
        paths = expanded.as(Array(String))

        roots.to_a.each do |root|
          paths.each_with_index do |candidate_path, ordinal|
            origin_path = join_relative(root.origin_prefix, candidate_path)
            case lookup.state(root.origin_root_id, origin_path)
            when CandidatePathState::Absent, CandidatePathState::Directory
              next
            when CandidatePathState::RegularFile
              return CandidateMatch.new(root.search_root_id, root.origin_root_id, origin_path, ordinal)
            when CandidatePathState::Symlink
              return CandidateRefusal.new(CandidateRefusalCode::SymlinkShadow, root.search_root_id, root.origin_root_id, origin_path)
            when CandidatePathState::BlockedAncestor
              return CandidateRefusal.new(CandidateRefusalCode::BlockedPath, root.search_root_id, root.origin_root_id, origin_path)
            when CandidatePathState::Unknown
              return CandidateRefusal.new(CandidateRefusalCode::IncompleteInventory, root.search_root_id, root.origin_root_id, origin_path)
            end
          end
        end

        CandidateNotFound.new
      end

      private def join_relative(prefix : String, path : String) : String
        prefix.empty? ? path : "#{prefix}/#{path}"
      end
    end
  end
end
