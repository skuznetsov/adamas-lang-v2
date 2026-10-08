require "digest/sha256"
require "json"
require "set"
require "c/fcntl"
require "c/unistd"
require "compiler/crystal/syntax"

require "./pin_full_ast_projection/types"
require "./pin_full_ast_projection/locations"
require "./pin_full_ast_projection/values"
require "./pin_full_ast_projection/schema"
require "./pin_full_ast_projection/graph"

alias PinFullAstJson = PinFullAstProjection::Json
alias PinFullAstObject = PinFullAstProjection::JsonObject

class PinFullAstInputError < Exception
  getter status : String
  getter observed_bytes : Int64?
  getter observed_sha256 : String?

  def initialize(@status : String, message : String, @observed_bytes : Int64? = nil, @observed_sha256 : String? = nil)
    super(message)
  end
end

class PinFullAstOutputError < Exception
  def initialize(message : String)
    super(message)
  end
end

def pin_full_ast_json(value : String) : PinFullAstJson
  PinFullAstProjection.j(value)
end

def pin_full_ast_json(value : Bool) : PinFullAstJson
  PinFullAstProjection.j(value)
end

def pin_full_ast_json(value : Int32) : PinFullAstJson
  PinFullAstProjection.j(value)
end

def pin_full_ast_json(value : Int64) : PinFullAstJson
  PinFullAstProjection.j(value)
end

def pin_full_ast_json(value : Nil) : PinFullAstJson
  PinFullAstProjection.j(nil)
end

def pin_full_ast_object(value : PinFullAstObject) : PinFullAstJson
  PinFullAstProjection.object(value)
end

def pin_full_ast_diagnostic(kind : String, message : String, line : Int32?, column : Int32?, size : Int32?) : PinFullAstJson
  pin_full_ast_object({
    "kind"    => pin_full_ast_json(kind),
    "message" => pin_full_ast_json(message[0, 512]),
    "line"    => pin_full_ast_json(line),
    "column"  => pin_full_ast_json(column),
    "size"    => pin_full_ast_json(size),
  })
end

def pin_full_ast_read_source(path : String, expected_bytes : Int64, expected_sha256 : String) : Tuple(Bytes, String)
  if path.includes?('\0')
    raise PinFullAstInputError.new("input_path", "source path contains a null byte")
  end

  flags = LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC
  fd = LibC.open(path.to_unsafe, flags)
  if fd == -1
    raise PinFullAstInputError.new("input_open", "source could not be opened as a no-follow regular file")
  end

  begin
    before = uninitialized LibC::Stat
    if LibC.fstat(fd, pointerof(before)) != 0
      raise PinFullAstInputError.new("input_stat", "could not stat opened source descriptor")
    end
    unless (before.st_mode & LibC::S_IFMT) == LibC::S_IFREG
      raise PinFullAstInputError.new("input_not_regular", "opened source is not a regular file")
    end
    if before.st_size < 0 || before.st_size > PinFullAstProjection::MAX_SOURCE_BYTES
      raise PinFullAstInputError.new("input_limit", "opened source exceeds 65536 bytes", before.st_size.to_i64)
    end

    buffer = Bytes.new(PinFullAstProjection::MAX_SOURCE_BYTES + 1)
    total = 0
    while total < buffer.size
      request = Math.min(8192, buffer.size - total)
      count = LibC.read(fd, buffer.to_unsafe + total, request.to_u64)
      if count == -1
        raise PinFullAstInputError.new("input_read", "bounded read of opened source failed", total.to_i64)
      end
      break if count == 0
      total += count.to_i32
    end

    if total > PinFullAstProjection::MAX_SOURCE_BYTES
      raise PinFullAstInputError.new("input_limit", "opened source exceeds 65536 bytes", total.to_i64)
    end

    after = uninitialized LibC::Stat
    if LibC.fstat(fd, pointerof(after)) != 0
      raise PinFullAstInputError.new("input_stat", "could not restat opened source descriptor", total.to_i64)
    end
    stable = before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
             before.st_size == after.st_size &&
             before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
             before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec &&
             before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec &&
             before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
    unless stable && (after.st_mode & LibC::S_IFMT) == LibC::S_IFREG
      raise PinFullAstInputError.new("input_changed", "opened source changed during bounded read", total.to_i64)
    end

    source_bytes = buffer[0, total].dup
    actual_sha256 = Digest::SHA256.hexdigest(source_bytes)
    unless total.to_i64 == expected_bytes && actual_sha256 == expected_sha256
      raise PinFullAstInputError.new("input_binding_mismatch", "opened source bytes differ from the caller-bound size or SHA-256", total.to_i64, actual_sha256)
    end
    {source_bytes, actual_sha256}
  ensure
    LibC.close(fd)
  end
end

def pin_full_ast_write_exclusive(path : String, bytes : String) : Nil
  if path.includes?('\0')
    raise PinFullAstOutputError.new("artifact path contains a null byte")
  end
  if bytes.bytesize > PinFullAstProjection::MAX_ARTIFACT_BYTES
    raise PinFullAstOutputError.new("artifact exceeds 16777216 bytes")
  end

  flags = LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL | LibC::O_NOFOLLOW | LibC::O_CLOEXEC
  fd = LibC.open(path.to_unsafe, flags, 0o600)
  if fd == -1
    raise PinFullAstOutputError.new("artifact destination could not be created exclusively")
  end

  closed = false
  begin
    stat = uninitialized LibC::Stat
    if LibC.fstat(fd, pointerof(stat)) != 0 || (stat.st_mode & LibC::S_IFMT) != LibC::S_IFREG
      raise PinFullAstOutputError.new("created artifact descriptor is not a regular file")
    end

    offset = 0
    raw = bytes.to_slice
    while offset < raw.size
      count = LibC.write(fd, raw.to_unsafe + offset, (raw.size - offset).to_u64)
      if count <= 0
        raise PinFullAstOutputError.new("writing projection artifact failed")
      end
      offset += count.to_i32
    end
    if LibC.fsync(fd) != 0
      raise PinFullAstOutputError.new("syncing projection artifact failed")
    end
    close_result = LibC.close(fd)
    closed = true
    if close_result != 0
      raise PinFullAstOutputError.new("closing projection artifact failed")
    end
  ensure
    LibC.close(fd) unless closed
  end
end

def pin_full_ast_main
  unless ARGV.size == 5
    STDERR.puts "usage: source_closure_full_ast_pin.cr SOURCE_PATH LOGICAL_MEMBER_PATH EXPECTED_SOURCE_BYTES EXPECTED_SOURCE_SHA256 OUTPUT_ARTIFACT"
    exit 64
  end

  source_path = ARGV[0]
  logical_path = ARGV[1]
  expected_source_bytes = ARGV[2].to_i64?
  expected_source_sha256 = ARGV[3]
  output_path = ARGV[4]
  unless expected_source_bytes && expected_source_bytes >= 0 && expected_source_bytes <= PinFullAstProjection::MAX_SOURCE_BYTES && expected_source_sha256.matches?(/\A[0-9a-f]{64}\z/)
    STDERR.puts "invalid caller-bound source size or SHA-256"
    exit 64
  end

  begin
    source_bytes, source_sha256 = pin_full_ast_read_source(source_path, expected_source_bytes, expected_source_sha256)
  rescue ex : PinFullAstInputError
    observed_bytes = ex.observed_bytes ? pin_full_ast_json(ex.observed_bytes.not_nil!) : pin_full_ast_json(nil)
    observed_sha256 = ex.observed_sha256 ? pin_full_ast_json(ex.observed_sha256.not_nil!) : pin_full_ast_json(nil)
    puts pin_full_ast_object({
      "schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1"),
      "source_path"       => pin_full_ast_json(logical_path),
      "source_bytes"      => observed_bytes,
      "source_sha256"     => observed_sha256,
      "parse_status"      => pin_full_ast_json("not_attempted"),
      "projection_status" => pin_full_ast_json(ex.status),
      "diagnostic"        => pin_full_ast_json(ex.message || "source input rejected"),
      "artifact_path"     => pin_full_ast_json(output_path),
      "artifact_bytes"    => pin_full_ast_json(nil),
      "artifact_sha256"   => pin_full_ast_json(nil),
      "artifact_status"   => pin_full_ast_json("not_written"),
    }).to_json
    exit 65
  end

  source = String.new(source_bytes)
  parse_status = "accepted"
  diagnostic = pin_full_ast_json(nil)
  tree = pin_full_ast_json(nil)
  projection_status = "not_attempted"

  begin
    parser = Crystal::Parser.new(source, nil, [Set(String).new])
    parser.filename = logical_path
    parser.wants_doc = false
    root = parser.parse
    parse_status = "accepted"
    begin
      tree = PinFullAstProjection.project(root)
      projection_status = "projected"
    rescue ex : PinFullAstProjection::ProjectionUnsupported
      projection_status = "unsupported"
      diagnostic = pin_full_ast_diagnostic("ProjectionUnsupported", ex.message || ex.reason, nil, nil, nil)
    rescue ex : PinFullAstProjection::ProjectionLimit
      projection_status = "resource_limit"
      diagnostic = pin_full_ast_diagnostic("ProjectionLimit", ex.message || ex.reason, nil, nil, nil)
    end
  rescue ex : Crystal::SyntaxException
    parse_status = "rejected"
    projection_status = "not_attempted"
    diagnostic = pin_full_ast_diagnostic("Crystal::SyntaxException", ex.message || "", ex.line_number, ex.column_number, ex.size)
  rescue ex : InvalidByteSequenceError
    parse_status = "rejected"
    projection_status = "not_attempted"
    diagnostic = pin_full_ast_diagnostic("InvalidByteSequenceError", ex.message || "", nil, nil, nil)
  end

  parser_configuration = pin_full_ast_object({
    "constructor"          => pin_full_ast_json("Crystal::Parser.new(source, nil, [Set(String).new])"),
    "filename"             => pin_full_ast_json(logical_path),
    "parse"                => pin_full_ast_json("parser.parse"),
    "wants_doc"            => pin_full_ast_json(false),
    "typechecking"         => pin_full_ast_json(false),
    "macro_expansion"      => pin_full_ast_json(false),
  })
  artifact = pin_full_ast_object({
    "schema" => pin_full_ast_json("adamas-pin-full-ast-result-v1"),
    "pin"    => pin_full_ast_object({
      "version" => pin_full_ast_json(PinFullAstProjection::PIN_VERSION),
      "commit"  => pin_full_ast_json(PinFullAstProjection::PIN_COMMIT),
      "tree"    => pin_full_ast_json(PinFullAstProjection::PIN_TREE),
    }),
    "schema_map_sha256" => pin_full_ast_json(PinFullAstProjection::SCHEMA_MAP_SHA256),
    "source" => pin_full_ast_object({
      "path"   => pin_full_ast_json(logical_path),
      "bytes"  => pin_full_ast_json(source_bytes.size.to_i64),
      "sha256" => pin_full_ast_json(source_sha256),
    }),
    "parser_configuration" => parser_configuration,
    "parse_status" => pin_full_ast_json(parse_status),
    "projection_status" => pin_full_ast_json(projection_status),
    "diagnostic" => diagnostic,
    "tree" => tree,
  })
  artifact_bytes = artifact.to_json + "\n"

  if artifact_bytes.bytesize > PinFullAstProjection::MAX_ARTIFACT_BYTES
    puts pin_full_ast_object({
      "schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1"),
      "source_path"       => pin_full_ast_json(logical_path),
      "source_bytes"      => pin_full_ast_json(source_bytes.size.to_i64),
      "source_sha256"     => pin_full_ast_json(source_sha256),
      "parse_status"      => pin_full_ast_json(parse_status),
      "projection_status" => pin_full_ast_json(projection_status),
      "diagnostic"        => pin_full_ast_json("artifact exceeds 16777216 bytes"),
      "artifact_path"     => pin_full_ast_json(output_path),
      "artifact_bytes"    => pin_full_ast_json(nil),
      "artifact_sha256"   => pin_full_ast_json(nil),
      "artifact_status"   => pin_full_ast_json("limit_exceeded_not_written"),
    }).to_json
    exit 0
  end

  begin
    pin_full_ast_write_exclusive(output_path, artifact_bytes)
  rescue ex : PinFullAstOutputError
    puts pin_full_ast_object({
      "schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1"),
      "source_path"       => pin_full_ast_json(logical_path),
      "source_bytes"      => pin_full_ast_json(source_bytes.size.to_i64),
      "source_sha256"     => pin_full_ast_json(source_sha256),
      "parse_status"      => pin_full_ast_json(parse_status),
      "projection_status" => pin_full_ast_json(projection_status),
      "diagnostic"        => pin_full_ast_json(ex.message || "projection artifact write failed"),
      "artifact_path"     => pin_full_ast_json(output_path),
      "artifact_bytes"    => pin_full_ast_json(nil),
      "artifact_sha256"   => pin_full_ast_json(nil),
      "artifact_status"   => pin_full_ast_json("write_failed_not_admitted"),
    }).to_json
    exit 73
  end

  artifact_sha256 = Digest::SHA256.hexdigest(artifact_bytes)
  puts pin_full_ast_object({
    "schema"            => pin_full_ast_json("adamas-pin-full-ast-terminal-v1"),
    "source_path"       => pin_full_ast_json(logical_path),
    "source_bytes"      => pin_full_ast_json(source_bytes.size.to_i64),
    "source_sha256"     => pin_full_ast_json(source_sha256),
    "parse_status"      => pin_full_ast_json(parse_status),
    "projection_status" => pin_full_ast_json(projection_status),
    "artifact_status"   => pin_full_ast_json("written"),
    "artifact_path"     => pin_full_ast_json(output_path),
    "artifact_bytes"    => pin_full_ast_json(artifact_bytes.bytesize.to_i64),
    "artifact_sha256"   => pin_full_ast_json(artifact_sha256),
  }).to_json
end

pin_full_ast_main
