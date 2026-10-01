require "digest/sha256"
require "json"
require "../../src/adamas_v2"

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

def closure_range(range : AdamasV2::SourceSpan | AdamasV2::RawByteRange) : ClosureJson
  object = ClosureObject.new
  object["start_byte"] = closure_json(range.start_byte)
  object["end_byte"] = closure_json(range.end_byte)
  closure_object(object)
end

def closure_lex_item(item : AdamasV2::LexItem?) : ClosureJson
  return closure_json(nil) unless item

  object = ClosureObject.new
  case item
  when AdamasV2::LexError
    object["kind"] = closure_json("LexError")
    object["code"] = closure_json(item.diagnostic.code.to_s)
    object["message"] = closure_json(item.diagnostic.message[0, 512])
    object["range"] = closure_range(item.diagnostic.offending_range)
  when AdamasV2::LexUnsupported
    object["kind"] = closure_json("LexUnsupported")
    object["code"] = closure_json(item.kind.to_s)
    object["message"] = closure_json("unsupported lexical item")
    object["range"] = closure_range(item.span)
  else
    raise ArgumentError.new("unexpected lexical gate item")
  end
  closure_object(object)
end

def closure_kind_inventory(tree : AdamasV2::SyntaxTree?) : ClosureJson
  counts = Hash(String, Int64).new(0_i64)
  sample = ClosureArray.new
  node_count = 0
  if syntax_tree = tree
    syntax_tree.nodes.each do |node|
      counts[node.kind.to_s] += 1
      node_count += 1
    end

    pending = [syntax_tree.root]
    until pending.empty?
      ref = pending.pop
      node = syntax_tree.resolve(ref)
      sample << closure_json(node.kind.to_s) if sample.size < 32
      node.children.reverse_each { |child| pending << child }
    end
  end
  count_json = ClosureObject.new
  counts.keys.sort.each { |kind| count_json[kind] = closure_json(counts[kind]) }
  object = ClosureObject.new
  object["node_count"] = closure_json(node_count)
  object["counts"] = closure_object(count_json)
  object["ordered_sample"] = closure_array(sample)
  object["sample_truncated"] = closure_json(node_count > sample.size)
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

    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("source-closure-baseline", path, "repository-src"),
      bytes
    )
    lexed = AdamasV2::Lexer.new(revision).lex
    first_error = lexed.items.find(&.is_a?(AdamasV2::LexError)).as?(AdamasV2::LexError)
    first_unsupported = lexed.items.find(&.is_a?(AdamasV2::LexUnsupported)).as?(AdamasV2::LexUnsupported)
    selected_gate = if lexed.invalid_encoding
                      "invalid_encoding"
                    elsif first_error
                      "lex_error"
                    elsif first_unsupported
                      "lex_unsupported"
                    else
                      "parser"
                    end

    parsed = AdamasV2::Parser.new(revision).parse
    issue_json = if issue = parsed.issue
                   issue_object = ClosureObject.new
                   issue_object["code"] = closure_json(issue.code.to_s)
                   message = issue.message
                   issue_object["message"] = closure_json(message[0, 512])
                   issue_object["message_truncated"] = closure_json(message.size > 512)
                   issue_object["range"] = closure_range(issue.range)
                   closure_object(issue_object)
                 else
                   closure_json(nil)
                 end
    row = ClosureObject.new
    row["path"] = closure_json(path)
    row["source_sha256"] = closure_json(observed_sha256)
    row["status"] = closure_json(parsed.status.to_s)
    row["phase"] = closure_json(parsed.status.complete? ? "complete" : (selected_gate == "parser" ? "parser" : "eager_lexer"))
    row["diagnostic"] = issue_json
    row["tree_present"] = closure_json(!parsed.tree.nil?)
    row["root_present"] = closure_json(!parsed.root.nil?)
    row["prefix_acceptance_inferred"] = closure_json(false)
    row["lexical_gate"] = closure_object({
      "selected"         => closure_json(selected_gate),
      "invalid_encoding" => lexed.invalid_encoding.try { |invalid| closure_object({
        "code"    => closure_json(invalid.diagnostic.code.to_s),
        "message" => closure_json(invalid.diagnostic.message[0, 512]),
        "range"   => closure_range(invalid.diagnostic.offending_range),
      }) } || closure_json(nil),
      "first_error"       => closure_lex_item(first_error),
      "first_unsupported" => closure_lex_item(first_unsupported),
    })
    row["node_kinds"] = closure_kind_inventory(parsed.tree)
    rows << closure_object(row)
  end

  output = ClosureObject.new
  output["schema"] = closure_json(1)
  output["adapter"] = closure_json("adamas-v2-candidate")
  output["manifest_sha256"] = closure_json(manifest_sha256)
  output["members"] = closure_array(rows)
  puts closure_object(output).to_json
end

main
