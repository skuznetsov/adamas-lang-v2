require "digest/sha256"
require "./pinned_crystal_profile_lock"
require "./pinned_crystal_profile_types"
require "./pinned_crystal_authority_decoder"
require "./compile_session_types"
require "./source_provider"
require "./pinned_crystal_candidate_state"

module AdamasV2
  # Read-only public identity for the profile selected by the product lock.
  # This view contains no inventory rows and cannot be used to construct an
  # environment or provider.
  class PinnedCrystalProfileDescriptor
    @target : String
    @authority_sha256 : String
    @crystal_version : String
    @crystal_commit : String
    @crystal_path_sha256 : String
    @pin_src_inventory_sha256 : String
    @pin_lib_inventory_sha256 : String

    def initialize(target : String, authority_sha256 : String, @crystal_version : String, @crystal_commit : String, @crystal_path_sha256 : String, @pin_src_inventory_sha256 : String, @pin_lib_inventory_sha256 : String)
      @target = String.new(target.to_slice)
      @authority_sha256 = String.new(authority_sha256.to_slice)
      @crystal_version = String.new(@crystal_version.to_slice)
      @crystal_commit = String.new(@crystal_commit.to_slice)
      @crystal_path_sha256 = String.new(@crystal_path_sha256.to_slice)
      @pin_src_inventory_sha256 = String.new(@pin_src_inventory_sha256.to_slice)
      @pin_lib_inventory_sha256 = String.new(@pin_lib_inventory_sha256.to_slice)
    end

    def target : String
      String.new(@target.to_slice)
    end

    def authority_sha256 : String
      String.new(@authority_sha256.to_slice)
    end

    def crystal_version : String
      String.new(@crystal_version.to_slice)
    end

    def crystal_commit : String
      String.new(@crystal_commit.to_slice)
    end

    def crystal_path_sha256 : String
      String.new(@crystal_path_sha256.to_slice)
    end

    def pin_src_inventory_sha256 : String
      String.new(@pin_src_inventory_sha256.to_slice)
    end

    def pin_lib_inventory_sha256 : String
      String.new(@pin_lib_inventory_sha256.to_slice)
    end
  end

  # The loader is the only public construction route. It accepts filesystem
  # locations and a target string, never caller-supplied authority rows,
  # inventory digests, or completeness claims.
  class PinnedCrystalSourceEnvironment
    AUTHORITY_READ_CHUNK = 8 * 1024

    getter profile : PinnedCrystalProfileDescriptor
    @document : PinnedCrystalProfile::AuthorityDocument
    @canonical_roots : Hash(String, String)
    @providers : Hash(String, FileSourceProvider)
    @inventory_lookup : PinnedCrystalCandidate::ImmutableCandidateStateLookup
    @entry_index : Hash(Tuple(String, String), PinnedCrystalProfile::AuthorityEntry)

    private def initialize(
      @profile : PinnedCrystalProfileDescriptor,
      @document : PinnedCrystalProfile::AuthorityDocument,
      canonical_roots : Hash(String, String),
      providers : Hash(String, FileSourceProvider),
      lookup : PinnedCrystalCandidate::ImmutableCandidateStateLookup,
      entry_index : Hash(Tuple(String, String), PinnedCrystalProfile::AuthorityEntry),
    )
      @canonical_roots = canonical_roots.dup
      @providers = providers.dup
      @inventory_lookup = lookup
      @entry_index = entry_index.dup
    end

    def self.load(
      authority_path : String,
      target : String,
      pin_src_root : String,
      pin_lib_root : String,
    ) : PinnedCrystalSourceEnvironment | PinnedProfileRefusal
      unless target == PinnedCrystalProfileLock::TARGET
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::TargetMismatch, "configured target differs from the product-locked target")
      end

      authority = read_locked_authority(authority_path)
      return authority if authority.is_a?(PinnedProfileRefusal)
      bytes = authority.as(Bytes)
      raw_sha = Digest::SHA256.hexdigest(bytes)
      unless raw_sha == PinnedCrystalProfileLock::AUTHORITY_SHA256
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityBindingMismatch, "authority bytes do not match the product lock")
      end

      decoded = PinnedCrystalProfile::AuthorityDecoder.decode(bytes)
      return decoded if decoded.is_a?(PinnedProfileRefusal)
      document = decoded.as(PinnedCrystalProfile::AuthorityDocument)
      unless document.sha256 == raw_sha && document.target == PinnedCrystalProfileLock::TARGET
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityBindingMismatch, "decoded authority identity differs from the product lock")
      end

      roots = {
        "pin-src" => validate_root_location(pin_src_root, "pin-src"),
        "pin-lib" => validate_root_location(pin_lib_root, "pin-lib"),
      }
      roots.each do |root_id, root_result|
        return root_result if root_result.is_a?(PinnedProfileRefusal)
      end
      canonical_roots = {
        "pin-src" => roots["pin-src"].as(String),
        "pin-lib" => roots["pin-lib"].as(String),
      }
      unless disjoint_roots?(canonical_roots["pin-src"], canonical_roots["pin-lib"])
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::InvalidRoot, "configured source roots overlap or name one physical directory")
      end

      providers = {} of String => FileSourceProvider
      canonical_roots.each do |root_id, canonical_root|
        resolution_root_id = "pinned-crystal:#{raw_sha}:#{root_id}"
        context = SourceProviderContext.new(
          canonical_root,
          "pinned-crystal:#{raw_sha}",
          resolution_root_id,
        )
        providers[root_id] = FileSourceProvider.new(context)
      end

      rows = [] of PinnedCrystalCandidate::InventoryRow
      entry_index = {} of Tuple(String, String) => PinnedCrystalProfile::AuthorityEntry
      {"pin-src" => document.pin_src, "pin-lib" => document.pin_lib}.each do |root_id, root|
        root.entries.each do |entry|
          kind = case entry.kind
                 when PinnedCrystalProfile::EntryKind::File      then PinnedCrystalCandidate::InventoryKind::File
                 when PinnedCrystalProfile::EntryKind::Directory then PinnedCrystalCandidate::InventoryKind::Directory
                 when PinnedCrystalProfile::EntryKind::Symlink   then PinnedCrystalCandidate::InventoryKind::Symlink
                 else
                   return PinnedProfileRefusal.new(PinnedProfileRefusalCode::InventoryMismatch, "authority entry kind is not a supported inventory kind")
                 end
          rows << PinnedCrystalCandidate::InventoryRow.new(root_id, entry.path, kind)
          entry_index[{root_id, entry.path}] = copy_entry(entry)
        end
      end
      lookup = PinnedCrystalCandidate::ImmutableCandidateStateLookup.new(["pin-src", "pin-lib"], rows)

      descriptor = PinnedCrystalProfileDescriptor.new(
        document.target,
        raw_sha,
        PinnedCrystalProfileLock::CRYSTAL_VERSION,
        PinnedCrystalProfileLock::CRYSTAL_COMMIT,
        document.crystal_path_sha256,
        document.pin_src.inventory_sha256,
        document.pin_lib.inventory_sha256,
      )
      new(descriptor, document, canonical_roots, providers, lookup, entry_index)
    rescue ex : File::Error | IO::Error | ArgumentError | TypeCastError
      PinnedProfileRefusal.new(PinnedProfileRefusalCode::InvalidRoot, "configured profile inputs could not be opened or validated")
    end

    def target : String
      @profile.target
    end

    def local_require_context_for(origin_root_id : String) : SourceProviderContext?
      provider = @providers[origin_root_id]?
      provider.try { |value| value.context }
    end

    def canonical_root_for(origin_root_id : String) : String?
      value = @canonical_roots[origin_root_id]?
      value.try { |path| String.new(path.to_slice) }
    end

    # These narrow accessors expose locked facts to the resolver without
    # exposing the mutable root-entry arrays or a profile constructor.
    def inventory_state(origin_root_id : String, relative_path : String) : PinnedCrystalCandidate::CandidatePathState
      @inventory_lookup.state(origin_root_id, relative_path)
    end

    def authority_entry(origin_root_id : String, relative_path : String) : PinnedCrystalProfile::AuthorityEntry?
      entry = @entry_index[{origin_root_id, relative_path}]?
      entry.try { |value| copy_entry(value) }
    end

    def authority_entries(origin_root_id : String) : Array(PinnedCrystalProfile::AuthorityEntry)?
      root = case origin_root_id
             when "pin-src" then @document.pin_src
             when "pin-lib" then @document.pin_lib
             else                return nil
             end
      root.entries.map { |entry| copy_entry(entry) }
    end

    def provider_resolution_root_id(origin_root_id : String) : String?
      provider = @providers[origin_root_id]?
      provider.try { |value| String.new(value.context.resolution_root_id.to_slice) }
    end

    def capture(
      selection : PinnedRequireSelected,
      ordinal : UInt64,
      max_bytes : Int64,
    ) : PinnedRequireCaptureResult
      unless selection.target == target && selection.expected_bytes >= 0 && selection.expected_bytes <= PinnedCrystalProfileLock::SELECTED_SOURCE_MAX_BYTES
        return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "selection does not belong to this bounded profile", selection)
      end

      provider = @providers[selection.origin_root_id]?
      return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "selection origin has no locked provider", selection) unless provider
      unless provider.context.resolution_root_id == selection.resolution_root_id
        return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "selection provider identity differs from the locked origin", selection)
      end

      entry = authority_entry_for_selection(selection)
      unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File &&
             entry.byte_count == selection.expected_bytes && entry.sha256 == selection.expected_sha256
        return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "selection does not match a locked regular-file row", selection)
      end

      limit = Math.min(max_bytes, selection.expected_bytes)
      return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::CaptureMismatch, "selected source exceeds the caller file budget", selection) if limit < selection.expected_bytes

      result = provider.capture(selection.canonical_path, ordinal, limit)
      case result
      when CapturedUnit
        captured = result
        unless captured.canonical_absolute_path == selection.canonical_path &&
               captured.key.resolution_root_id == selection.resolution_root_id &&
               captured.discovery_ordinal == ordinal
          return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "provider capture returned a different source identity", selection)
        end
        bytes = captured.revision.bytes
        unless bytes.size.to_i64 == selection.expected_bytes && captured.content_sha256 == selection.expected_sha256
          return PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::CaptureMismatch, "captured source bytes differ from the selected locked row", selection)
        end
        PinnedRequireCaptureSuccess.new(captured, selection)
      when SourceCaptureFailure
        PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "source provider refused the selected pinned source", selection, result)
      else
        PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "source provider returned an unsupported capture result", selection)
      end
    rescue ex : ArgumentError | File::Error | IO::Error
      PinnedRequireCaptureRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "selected pinned source could not be captured", selection)
    end

    def revalidate(
      selection : PinnedRequireSelected,
      captured : CapturedUnit,
      max_bytes : Int64,
    ) : PinnedRequireRevalidation
      unless selection.target == target && selection.expected_bytes >= 0 && selection.expected_bytes <= PinnedCrystalProfileLock::SELECTED_SOURCE_MAX_BYTES
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "selection does not belong to this bounded profile", captured)
      end

      provider = @providers[selection.origin_root_id]?
      return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "captured origin has no locked provider", captured) unless provider
      unless provider.context.resolution_root_id == selection.resolution_root_id &&
             provider.context.key_for(selection.canonical_path) == captured.key
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "captured unit does not match the locked provider identity", captured)
      end

      entry = authority_entry_for_selection(selection)
      unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File &&
             entry.byte_count == selection.expected_bytes && entry.sha256 == selection.expected_sha256
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "selection does not match a locked regular-file row", captured)
      end

      unless selection.canonical_path == captured.canonical_absolute_path &&
             selection.resolution_root_id == captured.key.resolution_root_id
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "captured unit does not match its locked selection", captured)
      end
      unless captured.byte_count == selection.expected_bytes && captured.content_sha256 == selection.expected_sha256
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureMismatch, "captured bytes differ from the selected locked row", captured)
      end

      limit = Math.min(max_bytes, selection.expected_bytes)
      if limit < selection.expected_bytes
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureMismatch, "selected source exceeds the caller file budget", captured)
      end

      result = provider.revalidate(captured, limit)
      case result
      when SourceRevalidationUnchanged
        PinnedRequireRevalidationSuccess.new(captured)
      when SourceRevalidationChanged
        PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureMismatch, "selected source changed after capture", captured)
      when SourceRevalidationFailure
        PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "provider refused source revalidation", captured, result)
      else
        PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "provider returned an unsupported revalidation result", captured)
      end
    rescue ex : ArgumentError | File::Error | IO::Error
      PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "selected source could not be revalidated", captured)
    end

    # Consumer-facing overload: provider identity comes from the captured
    # SourceUnitKey, then the canonical path is rebound to the locked row.
    # Literal spelling is deliberately absent from this decision.
    def revalidate(captured : CapturedUnit, max_bytes : Int64) : PinnedRequireRevalidation
      origin_root_id = origin_for_resolution_root(captured.key.resolution_root_id)
      return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "captured unit has no provider in this profile", captured) unless origin_root_id

      root = @canonical_roots[origin_root_id]?
      return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "captured origin root is absent", captured) unless root
      relative = relative_to_root(captured.canonical_absolute_path, root)
      return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::OriginMismatch, "captured path is outside its source origin", captured) unless relative

      entry = authority_entry(origin_root_id, relative)
      unless entry && entry.kind == PinnedCrystalProfile::EntryKind::File
        return PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::InvalidProfile, "captured path has no locked regular-file row", captured)
      end
      selection = PinnedRequireSelected.new(
        captured.canonical_absolute_path,
        origin_root_id,
        captured.key.resolution_root_id,
        target,
        "revalidation:#{origin_root_id}",
        nil,
        entry.byte_count.not_nil!,
        entry.sha256.not_nil!,
      )
      revalidate(selection, captured, max_bytes)
    rescue ex : ArgumentError | File::Error | IO::Error
      PinnedRequireRevalidationRefusal.new(PinnedRequireRefusalCode::CaptureFailure, "captured source identity could not be rebound", captured)
    end

    private def authority_entry_for_selection(selection : PinnedRequireSelected) : PinnedCrystalProfile::AuthorityEntry?
      root = @canonical_roots[selection.origin_root_id]?
      return nil unless root
      relative = relative_to_root(selection.canonical_path, root)
      return nil unless relative
      authority_entry(selection.origin_root_id, relative)
    rescue ex : ArgumentError
      nil
    end

    private def self.read_locked_authority(path : String) : Bytes | PinnedProfileRefusal
      unless safe_absolute_path?(path)
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityUnavailable, "authority path must be canonical, absolute, regular, and nonsymlink")
      end

      info = File.info(path, follow_symlinks: false)
      unless info.file? && info.size <= PinnedCrystalProfileLock::AUTHORITY_MAX_BYTES
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityTooLarge, "authority must be a regular file within the fixed byte cap")
      end

      buffer = IO::Memory.new
      chunk = Bytes.new(AUTHORITY_READ_CHUNK)
      File.open(path, "rb") do |file|
        file.read_buffering = false
        stored = 0
        while stored < PinnedCrystalProfileLock::AUTHORITY_MAX_BYTES
          amount = Math.min(AUTHORITY_READ_CHUNK, PinnedCrystalProfileLock::AUTHORITY_MAX_BYTES - stored).to_i
          count = file.read(chunk[0, amount])
          break if count == 0
          buffer.write(chunk[0, count])
          stored += count
        end
        sentinel = Bytes.new(1)
        if file.read(sentinel) > 0
          return PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityTooLarge, "authority grew beyond the fixed read cap")
        end
      end
      buffer.to_slice.dup
    rescue ex : File::Error | IO::Error
      PinnedProfileRefusal.new(PinnedProfileRefusalCode::AuthorityUnavailable, "authority file could not be read")
    end

    private def self.safe_absolute_path?(path : String) : Bool
      return false if path.includes?('\0')
      value = Path.new(path)
      return false unless value.absolute? && value.normalize(remove_final_separator: false).to_s == path
      return false unless File.realpath(path) == path

      components = value.parents
      components << value
      components.each_with_index do |component, index|
        info = File.info?(component.to_s, follow_symlinks: false)
        return false unless info
        return false if info.symlink?
        if index == components.size - 1
          return false unless info.file?
        else
          return false unless info.directory?
        end
      end
      true
    rescue ex : File::Error | IO::Error
      false
    end

    private def self.validate_root_location(path : String, root_id : String) : String | PinnedProfileRefusal
      unless safe_directory_path?(path)
        return PinnedProfileRefusal.new(PinnedProfileRefusalCode::InvalidRoot, "configured #{root_id} root must be a canonical nonsymlink directory")
      end
      String.new(path.to_slice)
    rescue ex : File::Error | IO::Error
      PinnedProfileRefusal.new(PinnedProfileRefusalCode::InvalidRoot, "configured #{root_id} root could not be inspected")
    end

    private def self.safe_directory_path?(path : String) : Bool
      return false if path.includes?('\0')
      value = Path.new(path)
      return false unless value.absolute? && value.normalize(remove_final_separator: false).to_s == path
      return false unless File.realpath(path) == path
      info = File.info(path, follow_symlinks: false)
      info.directory? && !info.symlink?
    end

    private def self.disjoint_roots?(left : String, right : String) : Bool
      left_parts = Path.new(left).parts
      right_parts = Path.new(right).parts
      return false if left_parts == right_parts
      !prefix_parts?(left_parts, right_parts) && !prefix_parts?(right_parts, left_parts)
    end

    private def self.prefix_parts?(prefix : Array(String), value : Array(String)) : Bool
      return false if prefix.size > value.size
      prefix.each_with_index.all? { |part, index| value[index] == part }
    end

    private def self.copy_entry(entry : PinnedCrystalProfile::AuthorityEntry) : PinnedCrystalProfile::AuthorityEntry
      PinnedCrystalProfile::AuthorityEntry.new(
        entry.path,
        entry.kind,
        entry.byte_count,
        entry.sha256,
        entry.symlink_target,
      )
    end

    private def copy_entry(entry : PinnedCrystalProfile::AuthorityEntry) : PinnedCrystalProfile::AuthorityEntry
      PinnedCrystalProfile::AuthorityEntry.new(
        entry.path,
        entry.kind,
        entry.byte_count,
        entry.sha256,
        entry.symlink_target,
      )
    end

    private def origin_for_resolution_root(resolution_root_id : String) : String?
      @providers.each do |origin_root_id, provider|
        return origin_root_id if provider.context.resolution_root_id == resolution_root_id
      end
      nil
    end

    private def relative_to_root(path : String, root : String) : String?
      prefix = root.ends_with?("/") ? root : "#{root}/"
      return nil unless path.starts_with?(prefix)
      relative = path.byte_slice(prefix.bytesize, path.bytesize - prefix.bytesize)
      return nil unless PinnedCrystalCandidate::InventoryRow.safe_relative_path?(relative)
      relative
    end
  end
end
