require "digest/sha256"
require "json"
require "set"
require "compiler/crystal/syntax"

PIN          = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
SAMPLE_LIMIT = 32

alias ClosureJson = JSON::Any
alias ClosureObject = Hash(String, ClosureJson)
alias ClosureArray = Array(ClosureJson)

def closure_json(value : String) : ClosureJson
  ClosureJson.new(value)
end

def closure_json(value : Bool) : ClosureJson
  ClosureJson.new(value)
end

def closure_json(value : Int) : ClosureJson
  ClosureJson.new(value.to_i64)
end

def closure_json(value : Nil) : ClosureJson
  ClosureJson.new(nil)
end

def closure_object(value : ClosureObject) : ClosureJson
  ClosureJson.new(value)
end

def closure_array(value : ClosureArray) : ClosureJson
  ClosureJson.new(value)
end

def closure_source_path(repo_root : String, path : String) : String
  parts = path.split('/')
  unless parts.size >= 2 && parts[0] == "src" && parts.none? { |part| part.empty? || part == "." || part == ".." || part.includes?("\\") }
    raise ArgumentError.new("manifest source path is not canonical: #{path}")
  end

  root = File.expand_path(repo_root)
  source_root = File.expand_path("src", root)
  resolved = File.expand_path(path, root)
  raise ArgumentError.new("manifest source path escapes src: #{path}") unless resolved.starts_with?(source_root + "/")

  current = root
  parts.each do |part|
    current = File.join(current, part)
    raise ArgumentError.new("manifest source path crosses a symlink: #{path}") if File.symlink?(current)
  end
  resolved
end

class SourceKindVisitor < Crystal::Visitor
  getter counts : Hash(String, Int64)
  getter ordered_sample : Array(String)
  getter node_count : Int64

  def initialize
    @counts = Hash(String, Int64).new(0_i64)
    @ordered_sample = [] of String
    @node_count = 0_i64
  end

  def visit_any(node)
    kind = node.class.name
    @counts[kind] += 1_i64
    @ordered_sample << kind if @ordered_sample.size < SAMPLE_LIMIT
    @node_count += 1_i64
    true
  end

  # The pinned Visitor has no generic visit implementation by default. This
  # explicit catch-all keeps traversal descending through every AST node.
  def visit(node : Crystal::ASTNode)
    true
  end
end

def kind_inventory(visitor : SourceKindVisitor) : ClosureJson
  counts = ClosureObject.new
  visitor.counts.keys.sort.each do |kind|
    counts[kind] = closure_json(visitor.counts[kind])
  end
  sample = ClosureArray.new
  visitor.ordered_sample.each { |kind| sample << closure_json(kind) }
  object = ClosureObject.new
  object["node_count"] = closure_json(visitor.node_count)
  object["counts"] = closure_object(counts)
  object["ordered_sample"] = closure_array(sample)
  object["sample_truncated"] = closure_json(visitor.node_count > visitor.ordered_sample.size)
  closure_object(object)
end

def main
  manifest = JSON.parse(File.read(ARGV[0]))
  manifest_sha256 = manifest["manifest_sha256"].as_s
  repo_root = File.expand_path("../..", __DIR__)
  manifested_root = manifest["git"].as_h["repo_root"].as_s
  raise "manifest repository root differs from adapter checkout" unless manifested_root == repo_root
  rows = ClosureArray.new

  manifest["closure"]["members"].as_a.each do |member|
    path = member["path"].as_s
    expected_sha256 = member["sha256"].as_s
    bytes = File.read(closure_source_path(repo_root, path)).to_slice.dup
    observed_sha256 = Digest::SHA256.hexdigest(bytes)
    raise "source changed after manifest capture: #{path}" unless observed_sha256 == expected_sha256

    source = String.new(bytes)
    row = ClosureObject.new
    row["path"] = closure_json(path)
    row["source_sha256"] = closure_json(observed_sha256)
    row["full_projection_status"] = closure_json("open")
    begin
      parser = Crystal::Parser.new(source, nil, [Set(String).new])
      parser.filename = path
      ast = parser.parse
      visitor = SourceKindVisitor.new
      ast.accept(visitor)
      row["parse_status"] = closure_json("accepted")
      row["diagnostic"] = closure_json(nil)
      row["node_kinds"] = kind_inventory(visitor)
    rescue ex : Crystal::SyntaxException
      diagnostic = ClosureObject.new
      diagnostic["kind"] = closure_json("Crystal::SyntaxException")
      diagnostic["message"] = closure_json((ex.message || "")[0, 512])
      diagnostic["line"] = closure_json(ex.line_number)
      diagnostic["column"] = closure_json(ex.column_number)
      diagnostic["size"] = closure_json(ex.size)
      diagnostic["range"] = closure_json(nil)
      diagnostic["range_note"] = closure_json("Crystal exposes line/column/size here, not a byte SourceSpan")
      row["parse_status"] = closure_json("rejected")
      row["diagnostic"] = closure_object(diagnostic)
      row["node_kinds"] = closure_json(nil)
    rescue ex : InvalidByteSequenceError
      diagnostic = ClosureObject.new
      diagnostic["kind"] = closure_json("InvalidByteSequenceError")
      diagnostic["message"] = closure_json((ex.message || "")[0, 512])
      diagnostic["line"] = closure_json(nil)
      diagnostic["column"] = closure_json(nil)
      diagnostic["size"] = closure_json(nil)
      diagnostic["range"] = closure_json(nil)
      diagnostic["range_note"] = closure_json("the pin reported invalid byte encoding without an exact byte range")
      row["parse_status"] = closure_json("rejected")
      row["diagnostic"] = closure_object(diagnostic)
      row["node_kinds"] = closure_json(nil)
    end
    rows << closure_object(row)
  end

  output = ClosureObject.new
  output["schema"] = closure_json(1)
  output["adapter"] = closure_json("pinned-crystal-source-closure")
  output["pin"] = closure_json(PIN)
  output["manifest_sha256"] = closure_json(manifest_sha256)
  output["members"] = closure_array(rows)
  puts closure_object(output).to_json
end

main
