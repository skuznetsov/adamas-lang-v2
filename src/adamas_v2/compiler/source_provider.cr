module AdamasV2
  # Filesystem identity for one compile-session workspace. The caller-selected
  # IDs stay opaque; the URI component is the canonical absolute path itself.
  struct SourceProviderContext
    getter canonical_project_root : String
    getter workspace_id : String
    getter resolution_root_id : String

    def initialize(project_root : String, workspace_id : String, resolution_root_id : String)
      canonical_root = File.realpath(project_root)
      raise ArgumentError.new("project root must resolve to an absolute path") unless Path.new(canonical_root).absolute?
      raise ArgumentError.new("project root must be a directory") unless File.info(canonical_root, follow_symlinks: false).directory?

      @canonical_project_root = String.new(canonical_root.to_slice)
      @workspace_id = String.new(workspace_id.to_slice)
      @resolution_root_id = String.new(resolution_root_id.to_slice)
    end

    # This is a pure mapping: callers must already have established that the
    # path is canonical and within this context's project root.
    def key_for(canonical_absolute_path : String) : SourceUnitKey
      SourceUnitKey.new(@workspace_id, canonical_absolute_path, @resolution_root_id)
    end
  end

  abstract class SourceProvider
    abstract def context : SourceProviderContext

    abstract def capture(
      canonical_absolute_path : String,
      discovery_ordinal : UInt64,
      max_bytes : Int64,
    ) : SourceCaptureResult

    abstract def revalidate(
      captured : CapturedUnit,
      max_bytes : Int64,
    ) : SourceRevalidation
  end

  private enum SourceProviderPathIssue
    Missing
    Unreadable
    NonCanonical
    OutsideRoot
    Symlink
    NonRegular
  end

  # The path and descriptor checks are best-effort, not an atomic filesystem
  # snapshot. A change restored before revalidation can evade digest detection,
  # and a checked leaf replaced by a FIFO before ordinary open can block there.
  class FileSourceProvider < SourceProvider
    READ_CHUNK_SIZE = 8 * 1024

    getter context : SourceProviderContext

    def initialize(@context : SourceProviderContext)
    end

    def initialize(*, project_root : String, workspace_id : String, resolution_root_id : String)
      @context = SourceProviderContext.new(project_root, workspace_id, resolution_root_id)
    end

    # Clamps both byte budgets before converting to the current Int32-backed
    # Bytes representation. This never computes limit + 1, so Int64::MAX is
    # safe and a zero remaining aggregate budget remains meaningful.
    def self.effective_read_limit(requested : Int64, aggregate_remaining : Int64) : Int64
      raise ArgumentError.new("requested byte limit must be nonnegative") if requested < 0
      raise ArgumentError.new("remaining aggregate byte limit must be nonnegative") if aggregate_remaining < 0

      Math.min(Math.min(requested, aggregate_remaining), Int32::MAX.to_i64)
    end

    # Reads at most limit bytes into growing storage, followed by one separate
    # sentinel byte. The sentinel is consumed only to distinguish exact-limit
    # EOF from an oversized source and is never included in the returned bytes.
    def self.read_bounded(io : IO, limit : Int64) : BoundedSourceRead
      effective_limit = effective_read_limit(limit, limit)
      buffer = IO::Memory.new
      chunk = Bytes.new(READ_CHUNK_SIZE)
      stored = 0_i64

      while stored < effective_limit
        request_size = Math.min((effective_limit - stored), chunk.size.to_i64).to_i32
        count = io.read(chunk[0, request_size])
        break if count == 0

        buffer.write(chunk[0, count])
        stored += count.to_i64
      end

      sentinel = Bytes.new(1)
      return BoundedSourceReadTooLarge.new if io.read(sentinel) > 0

      BoundedSourceReadComplete.new(buffer.to_slice)
    end

    def capture(
      canonical_absolute_path : String,
      discovery_ordinal : UInt64,
      max_bytes : Int64,
    ) : SourceCaptureResult
      limit = self.class.effective_read_limit(max_bytes, max_bytes)
      if issue = validate_path(canonical_absolute_path)
        return SourceCaptureFailure.new(capture_failure_code(issue), canonical_absolute_path)
      end

      result = read_path(canonical_absolute_path, limit)
      case result
      when BoundedSourceReadComplete
        bytes = result.bytes
        key = @context.key_for(canonical_absolute_path)
        revision = SourceRevision.capture(key, bytes)
        CapturedUnit.new(canonical_absolute_path, revision, discovery_ordinal)
      when BoundedSourceReadTooLarge
        SourceCaptureFailure.new(SourceCaptureFailureCode::TooLarge, canonical_absolute_path)
      when SourceProviderPathIssue
        SourceCaptureFailure.new(capture_failure_code(result), canonical_absolute_path)
      else
        raise "BUG: unexpected bounded source read result"
      end
    end

    def revalidate(captured : CapturedUnit, max_bytes : Int64) : SourceRevalidation
      path = captured.canonical_absolute_path
      limit = self.class.effective_read_limit(max_bytes, max_bytes)

      unless captured.key == @context.key_for(path) && captured.revision.unit == captured.key
        return SourceRevalidationFailure.new(SourceRevalidationFailureCode::NonCanonical, path)
      end

      if issue = validate_path(path)
        return SourceRevalidationFailure.new(revalidation_failure_code(issue), path)
      end

      result = read_path(path, limit)
      case result
      when BoundedSourceReadComplete
        digest = Digest::SHA256.hexdigest(result.bytes)
        if digest == captured.content_sha256
          SourceRevalidationUnchanged.new
        else
          SourceRevalidationChanged.new
        end
      when BoundedSourceReadTooLarge
        SourceRevalidationFailure.new(SourceRevalidationFailureCode::TooLarge, path)
      when SourceProviderPathIssue
        SourceRevalidationFailure.new(revalidation_failure_code(result), path)
      else
        raise "BUG: unexpected bounded source read result"
      end
    end

    private def validate_path(path : String) : SourceProviderPathIssue?
      return SourceProviderPathIssue::NonCanonical if path.includes?('\0')

      path_value = Path.new(path)
      return SourceProviderPathIssue::NonCanonical unless path_value.absolute?
      return SourceProviderPathIssue::NonCanonical unless path_value.normalize(remove_final_separator: false).to_s == path
      return SourceProviderPathIssue::OutsideRoot unless within_root?(path_value)

      components = path_value.parents
      components << path_value
      components.each_with_index do |component, index|
        leaf = index == components.size - 1
        if issue = inspect_component(component.to_s, leaf)
          return issue
        end
      end

      real_path_issue(path)
    end

    private def within_root?(path : Path) : Bool
      root_parts = Path.new(@context.canonical_project_root).parts
      path_parts = path.parts
      return false if path_parts.size < root_parts.size

      root_parts.each_with_index do |part, index|
        return false unless path_parts[index] == part
      end

      true
    end

    private def inspect_component(path : String, leaf : Bool) : SourceProviderPathIssue?
      begin
        info = File.info?(path, follow_symlinks: false)
        return SourceProviderPathIssue::Missing unless info
        return SourceProviderPathIssue::Symlink if info.symlink?
        return SourceProviderPathIssue::NonRegular if leaf && !info.file?
        return SourceProviderPathIssue::Unreadable if !leaf && !info.directory?
      rescue ex : File::NotFoundError
        return SourceProviderPathIssue::Missing
      rescue ex : File::Error | IO::Error
        return SourceProviderPathIssue::Unreadable
      end

      nil
    end

    private def real_path_issue(path : String) : SourceProviderPathIssue?
      begin
        return SourceProviderPathIssue::Symlink unless File.realpath(path) == path
      rescue ex : File::NotFoundError
        return SourceProviderPathIssue::Missing
      rescue ex : File::Error | IO::Error
        return SourceProviderPathIssue::Unreadable
      end

      nil
    end

    private def read_path(path : String, limit : Int64) : BoundedSourceRead | SourceProviderPathIssue
      # This is deliberately an ordinary blocking open. A checked regular
      # leaf replaced by a FIFO immediately before open can still stall here;
      # byte limits are not a wall-clock deadline or an atomic no-follow open.
      File.open(path, "rb") do |file|
        file.read_buffering = false
        return SourceProviderPathIssue::NonRegular unless file.info.file?

        self.class.read_bounded(file, limit)
      end
    rescue ex : File::NotFoundError
      SourceProviderPathIssue::Missing
    rescue ex : File::Error | IO::Error
      SourceProviderPathIssue::Unreadable
    end

    private def capture_failure_code(issue : SourceProviderPathIssue) : SourceCaptureFailureCode
      case issue
      when SourceProviderPathIssue::Missing    then SourceCaptureFailureCode::Missing
      when SourceProviderPathIssue::Symlink    then SourceCaptureFailureCode::Symlink
      when SourceProviderPathIssue::NonRegular then SourceCaptureFailureCode::Unreadable
      when SourceProviderPathIssue::Unreadable then SourceCaptureFailureCode::Unreadable
      else                                          SourceCaptureFailureCode::NonCanonical
      end
    end

    private def revalidation_failure_code(issue : SourceProviderPathIssue) : SourceRevalidationFailureCode
      case issue
      when SourceProviderPathIssue::Missing     then SourceRevalidationFailureCode::Missing
      when SourceProviderPathIssue::Symlink     then SourceRevalidationFailureCode::Symlink
      when SourceProviderPathIssue::NonRegular  then SourceRevalidationFailureCode::Unreadable
      when SourceProviderPathIssue::Unreadable  then SourceRevalidationFailureCode::Unreadable
      when SourceProviderPathIssue::OutsideRoot then SourceRevalidationFailureCode::OutsideRoot
      else                                           SourceRevalidationFailureCode::NonCanonical
      end
    end
  end
end
