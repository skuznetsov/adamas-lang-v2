require "./pinned_crystal_profile_lock"
require "./pinned_crystal_profile_types"
require "./pinned_crystal_source_environment"
require "./local_require_resolver"
require "./pinned_crystal_candidate_expansion"

module AdamasV2
  private enum PinnedLivePathState
    RegularFile
    Directory
    Symlink
    BlockedAncestor
    Absent
    Unknown
  end

  private struct PinnedLivePathFact
    getter state : PinnedLivePathState
    getter size : Int64?

    def initialize(@state : PinnedLivePathState, @size : Int64? = nil)
    end
  end

  private struct PinnedWildcardDirectoryChildren
    getter files : Array(String)
    getter directories : Array(String)

    def initialize(@files : Array(String), @directories : Array(String))
    end
  end

  class PinnedCrystalRequireResolver
    MAX_LITERAL_BYTES = 4_096

    @environment : PinnedCrystalSourceEnvironment

    def initialize(@environment : PinnedCrystalSourceEnvironment)
    end

    def resolve(
      target : String,
      consumer_origin_root_id : String?,
      consumer_path : String,
      literal : String,
    ) : PinnedRequireResolution
      unless target == @environment.target
        return refusal(PinnedRequireRefusalCode::TargetMismatch, "requested target differs from the loaded profile", literal, consumer_origin_root_id)
      end
      unless safe_literal_input?(literal) && consumer_path.ascii_only? && !consumer_path.includes?('\0')
        return refusal(PinnedRequireRefusalCode::UnsupportedRequire, "require spelling or consumer path is outside the bounded resolver input", literal, consumer_origin_root_id)
      end

      if origin_id = consumer_origin_root_id
        unless origin_id.in?("pin-src", "pin-lib")
          return refusal(PinnedRequireRefusalCode::OriginMismatch, "consumer origin is not a root in this pinned profile", literal, consumer_origin_root_id)
        end
        unless valid_pinned_consumer?(origin_id, consumer_path)
          return refusal(PinnedRequireRefusalCode::StaleProfile, "consumer path no longer matches its locked source origin", literal, consumer_origin_root_id)
        end

        if literal.starts_with?("./") || literal.starts_with?("../")
          return resolve_relative(origin_id, consumer_path, literal)
        end
      elsif literal.starts_with?("./") || literal.starts_with?("../")
        # Project-relative imports remain the project resolver's responsibility.
        return refusal(PinnedRequireRefusalCode::UnsupportedRequire, "project-relative require is not a pinned-source lookup", literal, nil)
      end

      resolve_bare(consumer_origin_root_id, literal)
    rescue ex : File::Error | IO::Error | ArgumentError
      refusal(PinnedRequireRefusalCode::StaleProfile, "live pinned-source state could not be checked", literal, consumer_origin_root_id)
    end

    private def resolve_relative(origin_root_id : String, consumer_path : String, literal : String) : PinnedRequireResolution
      return resolve_relative_wildcard(origin_root_id, consumer_path, literal) if literal.includes?('*')

      context = @environment.local_require_context_for(origin_root_id)
      return refusal(PinnedRequireRefusalCode::InvalidProfile, "relative consumer origin has no provider context", literal, origin_root_id) unless context

      local = LocalRequireResolver.new(context)
      result = local.resolve(consumer_path, literal)
      case result
      when LocalRequirePathFailure
        code = result.resolution == LocalRequireResolution::UnknownExternalDependency ? PinnedRequireRefusalCode::OriginMismatch : PinnedRequireRefusalCode::UnsupportedRequire
        refusal(code, "relative require did not resolve within its pinned origin", literal, origin_root_id)
      when LocalRequireTarget
        relative = relative_to_root(result.canonical_absolute_path, @environment.canonical_root_for(origin_root_id).not_nil!)
        return refusal(PinnedRequireRefusalCode::OriginMismatch, "relative require escaped its selected origin", literal, origin_root_id) unless relative
        live_state = check_candidate(origin_root_id, relative, literal)
        return live_state if live_state.is_a?(PinnedRequireRefusal)
        unless live_state == PinnedLivePathState::RegularFile
          return refusal(PinnedRequireRefusalCode::NotRegular, "relative require target is not a live locked regular file", literal, origin_root_id)
        end
        select_locked_file(
          origin_root_id,
          "origin-relative:#{origin_root_id}",
          nil,
          relative,
          literal,
          origin_root_id,
        )
      else
        refusal(PinnedRequireRefusalCode::UnsupportedRequire, "relative resolver returned an unsupported result", literal, origin_root_id)
      end
    end

    private def resolve_relative_wildcard(origin_root_id : String, consumer_path : String, literal : String) : PinnedRequireResolution
      spec = relative_wildcard_spec(literal)
      return refusal(PinnedRequireRefusalCode::UnsupportedRequire, "relative wildcard spelling is outside the terminal *.cr-directory slice", literal, origin_root_id) unless spec

      directory_spelling, recursive = spec
      root = @environment.canonical_root_for(origin_root_id)
      return refusal(PinnedRequireRefusalCode::InvalidProfile, "relative consumer origin has no canonical root", literal, origin_root_id) unless root

      directory_path = Path.new(File.join(File.dirname(consumer_path), directory_spelling)).normalize.to_s
      directory_relative = relative_to_root_or_root(directory_path, root)
      return refusal(PinnedRequireRefusalCode::OriginMismatch, "relative wildcard escaped its selected origin", literal, origin_root_id) unless directory_relative

      directory_state = if directory_relative.empty?
                          inspect_live_path(origin_root_id, directory_relative).state
                        else
                          checked = check_candidate(origin_root_id, directory_relative, literal)
                          return checked if checked.is_a?(PinnedRequireRefusal)
                          checked.as(PinnedLivePathState)
                        end
      case directory_state
      when PinnedLivePathState::Absent
        return PinnedRequireNotFound.new(literal, origin_root_id, @environment.target)
      when PinnedLivePathState::Directory
      when PinnedLivePathState::RegularFile
        return refusal(PinnedRequireRefusalCode::NotRegular, "relative wildcard target is not a directory", literal, origin_root_id)
      else
        return refusal(PinnedRequireRefusalCode::Blocked, "relative wildcard target is symlinked or could not be inspected", literal, origin_root_id)
      end

      entries = @environment.authority_entries(origin_root_id)
      return refusal(PinnedRequireRefusalCode::InvalidProfile, "relative wildcard origin has no complete locked inventory", literal, origin_root_id) unless entries
      children_by_parent = index_authority_children(entries)

      pending_directories = [directory_relative]
      selected_paths = [] of String
      until pending_directories.empty?
        current_directory = pending_directories.pop
        children = validate_wildcard_directory(origin_root_id, current_directory, literal, children_by_parent)
        return children if children.is_a?(PinnedRequireRefusal)
        validated = children.as(PinnedWildcardDirectoryChildren)
        selected_paths.concat(validated.files)

        if recursive
          index = validated.directories.size - 1
          while index >= 0
            pending_directories << validated.directories[index]
            index -= 1
          end
        end
      end

      search_root_id = "origin-relative:#{origin_root_id}"
      selections = [] of PinnedRequireSelected
      selected_paths.each_with_index do |relative_path, index|
        selected = select_locked_file(
          origin_root_id,
          search_root_id,
          index.to_i32,
          relative_path,
          literal,
          origin_root_id,
        )
        case selected
        when PinnedRequireSelected
          selections << selected
        when PinnedRequireRefusal
          return selected
        else
          return refusal(PinnedRequireRefusalCode::InvalidProfile, "relative wildcard selection returned an unsupported result", literal, origin_root_id)
        end
      end

      PinnedRequireExpansion.new(selections, origin_root_id, @environment.target, search_root_id)
    end

    private def relative_wildcard_spec(literal : String) : Tuple(String, Bool)?
      recursive = literal.ends_with?("/**")
      suffix_bytes = recursive ? 3 : 2
      return nil unless recursive || literal.ends_with?("/*")

      directory = literal.byte_slice(0, literal.bytesize - suffix_bytes)
      return nil unless valid_relative_wildcard_directory?(directory)
      {directory, recursive}
    end

    private def valid_relative_wildcard_directory?(directory : String) : Bool
      return true if directory == "." || directory == ".."

      remainder = if directory.starts_with?("./")
                    directory.byte_slice(2, directory.bytesize - 2)
                  elsif directory.starts_with?("../")
                    directory.byte_slice(3, directory.bytesize - 3)
                  else
                    return false
                  end
      return false if remainder.empty?
      remainder.split('/').all? { |segment| valid_wildcard_segment?(segment) }
    end

    private def valid_wildcard_segment?(segment : String) : Bool
      return false if segment.empty?
      segment.each_byte.all? do |byte|
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
          (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
          byte.in?(0x5f_u8, 0x2d_u8)
      end
    end

    private def index_authority_children(entries : Array(PinnedCrystalProfile::AuthorityEntry)) : Hash(String, Array(PinnedCrystalProfile::AuthorityEntry))
      result = {} of String => Array(PinnedCrystalProfile::AuthorityEntry)
      entries.each do |entry|
        parent = relative_parent(entry.path)
        siblings = result[parent]? || begin
          result[parent] = [] of PinnedCrystalProfile::AuthorityEntry
        end
        siblings << entry
      end
      result.each_value do |siblings|
        siblings.sort_by! { |entry| relative_basename(entry.path) }
      end
      result
    end

    private def validate_wildcard_directory(
      origin_root_id : String,
      relative_directory : String,
      literal : String,
      children_by_parent : Hash(String, Array(PinnedCrystalProfile::AuthorityEntry)),
    ) : PinnedWildcardDirectoryChildren | PinnedRequireRefusal
      expected_entries = children_by_parent[relative_directory]? || ([] of PinnedCrystalProfile::AuthorityEntry)
      expected_names = expected_entries.map { |entry| relative_basename(entry.path) }
      absolute_root = @environment.canonical_root_for(origin_root_id)
      return refusal(PinnedRequireRefusalCode::InvalidProfile, "relative wildcard origin has no canonical root", literal, origin_root_id) unless absolute_root
      absolute_directory = relative_directory.empty? ? absolute_root : File.join(absolute_root, relative_directory)

      live_names = [] of String
      Dir.open(absolute_directory) do |directory|
        directory.each_child do |name|
          if live_names.size >= expected_names.size
            return refusal(PinnedRequireRefusalCode::StaleProfile, "relative wildcard directory contains an unlisted child", literal, origin_root_id)
          end
          live_names << name
        end
      end
      expected_names.sort!
      live_names.sort!
      unless live_names == expected_names
        return refusal(PinnedRequireRefusalCode::StaleProfile, "relative wildcard directory differs from its locked inventory", literal, origin_root_id)
      end

      files = [] of String
      directories = [] of String
      expected_entries.each do |entry|
        relative_path = entry.path
        state = check_candidate(origin_root_id, relative_path, literal)
        return state if state.is_a?(PinnedRequireRefusal)

        case {entry.kind, state.as(PinnedLivePathState)}
        when {PinnedCrystalProfile::EntryKind::File, PinnedLivePathState::RegularFile}
          files << relative_path if relative_path.ends_with?(".cr")
        when {PinnedCrystalProfile::EntryKind::Directory, PinnedLivePathState::Directory}
          directories << relative_path
        when {PinnedCrystalProfile::EntryKind::Symlink, _}
          return refusal(PinnedRequireRefusalCode::Blocked, "relative wildcard directory contains a locked symlink", literal, origin_root_id)
        else
          return refusal(PinnedRequireRefusalCode::StaleProfile, "relative wildcard child changed type after profile loading", literal, origin_root_id)
        end
      end

      PinnedWildcardDirectoryChildren.new(files, directories)
    end

    private def relative_parent(path : String) : String
      index = path.rindex('/')
      index ? path.byte_slice(0, index) : ""
    end

    private def relative_basename(path : String) : String
      index = path.rindex('/')
      index ? path.byte_slice(index + 1, path.bytesize - index - 1) : path
    end

    private def resolve_bare(consumer_origin_root_id : String?, literal : String) : PinnedRequireResolution
      expanded = PinnedCrystalCandidate::CrystalPathExpansion.candidates(literal)
      if refusal = expanded.as?(PinnedCrystalCandidate::CandidateRefusal)
        return candidate_refusal(refusal, literal, consumer_origin_root_id)
      end
      candidate_paths = expanded.as(Array(String))

      roots = effective_search_roots(literal, consumer_origin_root_id)
      return roots if roots.is_a?(PinnedRequireRefusal)

      roots.as(PinnedCrystalCandidate::SearchRootVector).to_a.each do |search_root|
        candidate_paths.each_with_index do |candidate_path, expansion_ordinal|
          relative = join_relative(search_root.origin_prefix, candidate_path)
          state = check_candidate(search_root.origin_root_id, relative, literal)
          return state if state.is_a?(PinnedRequireRefusal)
          next if state == PinnedLivePathState::Absent || state == PinnedLivePathState::Directory

          if state == PinnedLivePathState::RegularFile
            return select_locked_file(
              search_root.origin_root_id,
              search_root.search_root_id,
              expansion_ordinal.to_i32,
              relative,
              literal,
              consumer_origin_root_id,
            )
          end

          return refusal(PinnedRequireRefusalCode::Blocked, "pinned source candidate is symlinked or blocked", literal, consumer_origin_root_id)
        end
      end

      PinnedRequireNotFound.new(literal, consumer_origin_root_id, @environment.target)
    end

    private def effective_search_roots(literal : String, consumer_origin_root_id : String?) : PinnedCrystalCandidate::SearchRootVector | PinnedRequireRefusal
      base_roots = PinnedCrystalCandidate::SearchRootVector.new([
        PinnedCrystalCandidate::SearchRoot.new("pin-lib", "pin-lib"),
        PinnedCrystalCandidate::SearchRoot.new("pin-src", "pin-src"),
      ])
      target_rows = [] of PinnedCrystalCandidate::TargetRootCandidate
      [
        {"pin-lib", "lib_c/aarch64-darwin"},
        {"pin-src", "lib_c/aarch64-darwin"},
      ].each do |(root_id, relative_path)|
        expected_state = @environment.inventory_state(root_id, relative_path)
        live_fact = inspect_live_path(root_id, relative_path)
        return refusal(PinnedRequireRefusalCode::Blocked, "target root or ancestor is symlinked/blocked", literal, consumer_origin_root_id) if live_fact.state.in?(PinnedLivePathState::Symlink, PinnedLivePathState::BlockedAncestor)

        target_state = case {expected_state, live_fact.state}
                       when {PinnedCrystalCandidate::CandidatePathState::Absent, PinnedLivePathState::Absent}
                         PinnedCrystalCandidate::TargetPathState::Absent
                       when {PinnedCrystalCandidate::CandidatePathState::Directory, PinnedLivePathState::Directory}
                         PinnedCrystalCandidate::TargetPathState::PresentDirectory
                       when {PinnedCrystalCandidate::CandidatePathState::Unknown, _}
                         return refusal(PinnedRequireRefusalCode::InvalidProfile, "target root is not covered by a complete locked inventory", literal, consumer_origin_root_id)
                       when {_, PinnedLivePathState::Unknown}
                         return refusal(PinnedRequireRefusalCode::Blocked, "target root could not be inspected", literal, consumer_origin_root_id)
                       else
                         return refusal(PinnedRequireRefusalCode::StaleProfile, "target-root presence or type changed after profile loading", literal, consumer_origin_root_id)
                       end
        search_root_id = root_id
        target_rows << PinnedCrystalCandidate::TargetRootCandidate.new(search_root_id, relative_path, target_state)
      end

      appended = PinnedCrystalCandidate::CandidateResolver.append_target_root_once(
        base_roots,
        PinnedCrystalCandidate::TargetRootVector.new(target_rows),
      )
      case appended
      when PinnedCrystalCandidate::SearchRootVector
        appended
      when PinnedCrystalCandidate::CandidateRefusal
        candidate_refusal(appended, literal, consumer_origin_root_id)
      else
        refusal(PinnedRequireRefusalCode::InvalidProfile, "target search-root expansion returned an unsupported result", literal, consumer_origin_root_id)
      end
    end

    private def check_candidate(origin_root_id : String, relative_path : String, literal : String = "") : PinnedLivePathState | PinnedRequireRefusal
      expected = @environment.inventory_state(origin_root_id, relative_path)
      fact = inspect_live_path(origin_root_id, relative_path)
      return refusal(PinnedRequireRefusalCode::Blocked, "candidate path is symlinked or has a blocked ancestor", literal, origin_root_id) if fact.state.in?(PinnedLivePathState::Symlink, PinnedLivePathState::BlockedAncestor)

      case expected
      when PinnedCrystalCandidate::CandidatePathState::Absent
        return PinnedLivePathState::Absent if fact.state == PinnedLivePathState::Absent
        refusal(PinnedRequireRefusalCode::StaleProfile, "a previously absent candidate is now present", literal, origin_root_id)
      when PinnedCrystalCandidate::CandidatePathState::Directory
        return PinnedLivePathState::Directory if fact.state == PinnedLivePathState::Directory
        refusal(PinnedRequireRefusalCode::StaleProfile, "a locked candidate directory changed", literal, origin_root_id)
      when PinnedCrystalCandidate::CandidatePathState::RegularFile
        entry = @environment.authority_entry(origin_root_id, relative_path)
        unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File
          return refusal(PinnedRequireRefusalCode::InvalidProfile, "candidate file has no locked content row", literal, origin_root_id)
        end
        return refusal(PinnedRequireRefusalCode::StaleProfile, "a locked candidate file changed type or size", literal, origin_root_id) unless fact.state == PinnedLivePathState::RegularFile && fact.size == entry.byte_count
        PinnedLivePathState::RegularFile
      when PinnedCrystalCandidate::CandidatePathState::Symlink
        refusal(PinnedRequireRefusalCode::Blocked, "candidate is a locked symlink shadow", literal, origin_root_id)
      when PinnedCrystalCandidate::CandidatePathState::BlockedAncestor
        refusal(PinnedRequireRefusalCode::Blocked, "candidate has a locked non-directory ancestor", literal, origin_root_id)
      when PinnedCrystalCandidate::CandidatePathState::Unknown
        refusal(PinnedRequireRefusalCode::InvalidProfile, "candidate is outside a complete locked inventory", literal, origin_root_id)
      else
        refusal(PinnedRequireRefusalCode::InvalidProfile, "candidate inventory returned an unsupported path state", literal, origin_root_id)
      end
    end

    private def inspect_live_path(origin_root_id : String, relative_path : String) : PinnedLivePathFact
      root = @environment.canonical_root_for(origin_root_id)
      return PinnedLivePathFact.new(PinnedLivePathState::Unknown) unless root
      return PinnedLivePathFact.new(PinnedLivePathState::Unknown) unless root_still_canonical?(root)
      return PinnedLivePathFact.new(PinnedLivePathState::Directory) if relative_path.empty?
      return PinnedLivePathFact.new(PinnedLivePathState::Unknown) unless PinnedCrystalCandidate::InventoryRow.safe_relative_path?(relative_path)

      parts = relative_path.split('/')
      current = root
      parts.each_with_index do |part, index|
        current = File.join(current, part)
        leaf = index == parts.size - 1
        info = File.info?(current, follow_symlinks: false)
        return PinnedLivePathFact.new(PinnedLivePathState::Absent) unless info
        return PinnedLivePathFact.new(leaf ? PinnedLivePathState::Symlink : PinnedLivePathState::BlockedAncestor) if info.symlink?

        if leaf
          return PinnedLivePathFact.new(PinnedLivePathState::RegularFile, info.size) if info.file?
          return PinnedLivePathFact.new(PinnedLivePathState::Directory) if info.directory?
          return PinnedLivePathFact.new(PinnedLivePathState::Unknown)
        end
        return PinnedLivePathFact.new(PinnedLivePathState::BlockedAncestor) unless info.directory?
      end
      PinnedLivePathFact.new(PinnedLivePathState::Unknown)
    rescue ex : File::Error | IO::Error
      PinnedLivePathFact.new(PinnedLivePathState::Unknown)
    end

    private def root_still_canonical?(root : String) : Bool
      info = File.info?(root, follow_symlinks: false)
      !!info && info.directory? && !info.symlink? && File.realpath(root) == root
    rescue ex : File::Error | IO::Error
      false
    end

    private def valid_pinned_consumer?(origin_root_id : String, consumer_path : String) : Bool
      root = @environment.canonical_root_for(origin_root_id)
      return false unless root
      relative = relative_to_root(consumer_path, root)
      return false unless relative
      expected = @environment.inventory_state(origin_root_id, relative)
      fact = inspect_live_path(origin_root_id, relative)
      return false unless expected == PinnedCrystalCandidate::CandidatePathState::RegularFile
      return false unless fact.state == PinnedLivePathState::RegularFile
      entry = @environment.authority_entry(origin_root_id, relative)
      !!entry && entry.kind == PinnedCrystalProfile::EntryKind::File && fact.size == entry.byte_count
    end

    private def select_locked_file(
      origin_root_id : String,
      search_root_id : String,
      expansion_ordinal : Int32?,
      relative_path : String,
      literal : String,
      consumer_origin_root_id : String?,
    ) : PinnedRequireResolution
      entry = @environment.authority_entry(origin_root_id, relative_path)
      unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File && entry.byte_count && entry.sha256
        return refusal(PinnedRequireRefusalCode::InvalidProfile, "selected candidate has no locked regular-file digest", literal, consumer_origin_root_id)
      end
      absolute_root = @environment.canonical_root_for(origin_root_id)
      resolution_root_id = @environment.provider_resolution_root_id(origin_root_id)
      unless absolute_root && resolution_root_id
        return refusal(PinnedRequireRefusalCode::InvalidProfile, "selected candidate origin has no provider identity", literal, consumer_origin_root_id)
      end
      absolute_path = File.join(absolute_root, relative_path)
      PinnedRequireSelected.new(
        absolute_path,
        origin_root_id,
        resolution_root_id,
        @environment.target,
        search_root_id,
        expansion_ordinal,
        entry.byte_count.not_nil!,
        entry.sha256.not_nil!,
      )
    end

    private def candidate_refusal(
      refusal : PinnedCrystalCandidate::CandidateRefusal,
      literal : String,
      origin_root_id : String?,
    ) : PinnedRequireRefusal
      code = case refusal.code
             when PinnedCrystalCandidate::CandidateRefusalCode::UnsupportedSpelling,
                  PinnedCrystalCandidate::CandidateRefusalCode::WildcardGuardOnly
               PinnedRequireRefusalCode::UnsupportedRequire
             when PinnedCrystalCandidate::CandidateRefusalCode::SymlinkShadow,
                  PinnedCrystalCandidate::CandidateRefusalCode::BlockedPath
               PinnedRequireRefusalCode::Blocked
             when PinnedCrystalCandidate::CandidateRefusalCode::TargetProfileUnknown,
                  PinnedCrystalCandidate::CandidateRefusalCode::IncompleteInventory,
                  PinnedCrystalCandidate::CandidateRefusalCode::TargetProfileMismatch
               PinnedRequireRefusalCode::InvalidProfile
             else
               PinnedRequireRefusalCode::InvalidProfile
             end
      refusal(code, "pinned candidate expansion was refused by the locked profile", literal, origin_root_id)
    end

    private def refusal(
      code : PinnedRequireRefusalCode,
      message : String,
      literal : String,
      origin_root_id : String?,
    ) : PinnedRequireRefusal
      PinnedRequireRefusal.new(code, message, literal, origin_root_id, @environment.target)
    end

    private def safe_literal_input?(literal : String) : Bool
      !literal.empty? && literal.bytesize <= MAX_LITERAL_BYTES && literal.ascii_only? && !literal.includes?('\0')
    end

    private def relative_to_root(path : String, root : String) : String?
      prefix = root.ends_with?("/") ? root : "#{root}/"
      return nil unless path.starts_with?(prefix)
      relative = path.byte_slice(prefix.bytesize, path.bytesize - prefix.bytesize)
      return nil unless PinnedCrystalCandidate::InventoryRow.safe_relative_path?(relative)
      relative
    end

    private def relative_to_root_or_root(path : String, root : String) : String?
      return "" if path == root
      relative_to_root(path, root)
    end

    private def join_relative(prefix : String, path : String) : String
      prefix.empty? ? path : "#{prefix}/#{path}"
    end
  end

  class PinnedCrystalSourceEnvironment
    def resolve(
      target : String,
      consumer_origin_root_id : String?,
      consumer_path : String,
      literal : String,
    ) : PinnedRequireResolution
      PinnedCrystalRequireResolver.new(self).resolve(target, consumer_origin_root_id, consumer_path, literal)
    end
  end
end
