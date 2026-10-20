require "adamas_v2"
require "digest/sha256"
require "json"

include AdamasV2

class ProjectionUnsupported < Exception
  getter reason : String

  def initialize(@reason : String)
    super(@reason)
  end
end

RECORD_SCHEMA   = "common-control-ast-record/v2"
MANIFEST_SCHEMA = "common-control-ast-diff/v1"

def jstr(value : String) : JSON::Any
  JSON::Any.new(value)
end

def jbool(value : Bool) : JSON::Any
  JSON::Any.new(value)
end

def jint(value : Int64) : JSON::Any
  JSON::Any.new(value)
end

def jarr(values : Array(JSON::Any)) : JSON::Any
  JSON::Any.new(values)
end

def jnode(tag : String, values : Hash(String, JSON::Any) = {} of String => JSON::Any) : JSON::Any
  fields = {"tag" => jstr(tag)} of String => JSON::Any
  values.each { |key, value| fields[key] = value }
  JSON::Any.new(fields)
end

def jrecord(values : Hash(String, JSON::Any)) : JSON::Any
  fields = {"schema" => jstr(RECORD_SCHEMA)} of String => JSON::Any
  values.each { |key, value| fields[key] = value }
  JSON::Any.new(fields)
end

def canonical_i32_decimal?(text : String) : Bool
  return false unless text.matches?(/\A(?:0|[1-9][0-9]*)\z/)
  return false if text.size > 10
  return false if text.size == 10 && text > "2147483647"
  true
end

def source_text(revision : SourceRevision, node : SyntaxNode) : String
  String.new(revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i])
end

def resolved_children(tree : SyntaxTree, node : SyntaxNode) : Array(SyntaxNode)
  node.children.map { |ref| tree.resolve(ref) }
end

def normalize_body(tree : SyntaxTree, nodes : Array(SyntaxNode)) : JSON::Any
  case nodes.size
  when 0
    jnode("nop")
  when 1
    normalize(tree, nodes.first)
  else
    jnode("seq", {"items" => jarr(nodes.map { |child| normalize(tree, child) })})
  end
end

def candidate_kind_name(kind : SyntaxNodeKind) : String
  case kind
  when SyntaxNodeKind::Nop              then "nop"
  when SyntaxNodeKind::NumberLiteral    then "number"
  when SyntaxNodeKind::BoolLiteral      then "bool"
  when SyntaxNodeKind::Var              then "var"
  when SyntaxNodeKind::Expressions      then "seq"
  when SyntaxNodeKind::ExpressionsParen then "group"
  when SyntaxNodeKind::Call             then "call"
  when SyntaxNodeKind::If               then "if"
  when SyntaxNodeKind::Unless           then "unless"
  when SyntaxNodeKind::Case             then "case"
  else
    raise ProjectionUnsupported.new("unmapped candidate parser root: #{kind}")
  end
end

def normalize_root(tree : SyntaxTree) : JSON::Any
  root = tree.resolve(tree.root)
  kind = candidate_kind_name(root.kind)
  jnode("root", {"kind" => jstr(kind), "value" => normalize(tree, root)})
end

def normalize(tree : SyntaxTree, node : SyntaxNode) : JSON::Any
  children = resolved_children(tree, node)
  case node.kind
  when SyntaxNodeKind::Nop
    jnode("nop")
  when SyntaxNodeKind::NumberLiteral
    payload = node.integer_literal || raise ProjectionUnsupported.new("NumberLiteral has no authenticated integer payload")
    raw = source_text(tree.revision, node)
    unless payload.kind == IntegerLiteralKind::Decimal && payload.raw_spelling == raw && canonical_i32_decimal?(raw) && payload.value == raw.to_i64
      raise ProjectionUnsupported.new("number is outside the authenticated unsuffixed decimal i32 subset")
    end
    jnode("number", {"text" => jstr(raw), "kind" => jstr("i32")})
  when SyntaxNodeKind::BoolLiteral
    token = source_text(tree.revision, node)
    unless token == "true" || token == "false"
      raise ProjectionUnsupported.new("BoolLiteral source token is not true/false")
    end
    jnode("bool", {"value" => jbool(token == "true")})
  when SyntaxNodeKind::Var
    name = node.name || raise ProjectionUnsupported.new("Var has no name")
    jnode("var", {"name" => jstr(name)})
  when SyntaxNodeKind::Expressions
    jnode("seq", {"items" => jarr(children.map { |child| normalize(tree, child) })})
  when SyntaxNodeKind::ExpressionsParen
    raise ProjectionUnsupported.new("parenthesized expression has unexpected arity") unless children.size == 1
    jnode("group", {"value" => normalize(tree, children.first)})
  when SyntaxNodeKind::Call
    raise ProjectionUnsupported.new("Call has receiver/arguments or missing name") unless children.empty? && node.name
    form = node.call_form || raise ProjectionUnsupported.new("Call has no form")
    unless form == CallForm::Implicit || form == CallForm::ParenthesizedDirect
      raise ProjectionUnsupported.new("Call form is outside the closed bare-name subset")
    end
    jnode("call", {
      "form"     => jstr(form == CallForm::Implicit ? "implicit" : "parenthesized_direct"),
      "name"     => jstr(node.name.not_nil!),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr([] of JSON::Any),
    })
  when SyntaxNodeKind::If
    raise ProjectionUnsupported.new("If has unexpected arity") unless children.size == 3
    jnode("if", {
      "condition" => normalize(tree, children[0]),
      "then"      => normalize(tree, children[1]),
      "else"      => normalize(tree, children[2]),
    })
  when SyntaxNodeKind::Unless
    raise ProjectionUnsupported.new("Unless has unexpected arity") unless children.size == 3
    jnode("unless", {
      "condition" => normalize(tree, children[0]),
      "then"      => normalize(tree, children[1]),
      "else"      => normalize(tree, children[2]),
    })
  when SyntaxNodeKind::Case
    raise ProjectionUnsupported.new("subjectless or empty Case is outside this subset") if children.size < 2
    subject = children[0]
    arms = [] of JSON::Any
    else_value = jnode("nop")
    saw_else = false
    children[1..].each_with_index do |arm, position|
      case arm.kind
      when SyntaxNodeKind::WhenArm
        raise ProjectionUnsupported.new("When follows ElseArm") if saw_else
        parts = resolved_children(tree, arm)
        raise ProjectionUnsupported.new("WhenArm shape is outside this subset") unless parts.size == 2 && parts[0].kind == SyntaxNodeKind::WhenHeader && parts[1].kind == SyntaxNodeKind::WhenBody
        conditions = resolved_children(tree, parts[0])
        raise ProjectionUnsupported.new("empty When condition list") if conditions.empty?
        arms << jnode("when", {
          "conditions" => jarr(conditions.map { |condition| normalize(tree, condition) }),
          "body"       => normalize_body(tree, resolved_children(tree, parts[1])),
        })
      when SyntaxNodeKind::ElseArm
        raise ProjectionUnsupported.new("duplicate or nonfinal ElseArm") if saw_else || position != children.size - 2
        saw_else = true
        else_value = normalize_body(tree, resolved_children(tree, arm))
      else
        raise ProjectionUnsupported.new("Case has a non-arm child")
      end
    end
    jnode("case", {"subject" => normalize(tree, subject), "whens" => jarr(arms), "else" => else_value})
  else
    raise ProjectionUnsupported.new("unmapped candidate syntax node: #{node.kind}")
  end
end

def range_json(range : SourceSpan | RawByteRange) : JSON::Any
  jnode("range", {"start_byte" => jint(range.start_byte), "end_byte" => jint(range.end_byte)})
end

def authenticated_source(manifest_row : JSON::Any, fixture_root : String) : {String, String}
  id = manifest_row["id"].as_s
  relative = manifest_row["path"].as_s
  if relative.starts_with?("/") || relative.split('/').any? { |part| part == ".." || part.empty? }
    raise "unsafe fixture path for #{id}"
  end
  source = File.read(File.join(fixture_root, relative))
  expected_bytes = manifest_row["bytes"].as_i64
  expected_sha = manifest_row["sha256"].as_s
  actual_sha = Digest::SHA256.hexdigest(source)
  unless source.bytesize == expected_bytes && actual_sha == expected_sha
    raise "fixture authentication failed for #{id}"
  end
  {id, source}
end

abort "usage: candidate_normalized_ast_probe MANIFEST FIXTURE_ROOT" unless ARGV.size == 2
manifest = JSON.parse(File.read(ARGV[0]))
raise "unexpected manifest schema" unless manifest["schema"].as_s == MANIFEST_SCHEMA
rows = manifest["fixtures"].as_a
raise "manifest fixture roster must be nonempty" if rows.empty?
rows.each do |row|
  id, source = authenticated_source(row, ARGV[1])
  digest = Digest::SHA256.hexdigest(source)
  uri = "mem://common-control-ast-diff/#{id}"
  revision = SourceRevision.capture(SourceUnitKey.new("common-control-ast-diff", uri, "root"), source.to_slice)
  result = Parser.new(revision).parse
  status = result.status.to_s.downcase
  if result.status.complete?
    begin
      tree = result.tree.not_nil!
      normalized = normalize_root(tree)
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr(status), "source_sha256" => jstr(digest), "projection_status" => jstr("mapped"), "normalized" => normalized}).to_json
    rescue error : ProjectionUnsupported
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr(status), "source_sha256" => jstr(digest), "projection_status" => jstr("incomparable"), "projection_error" => jstr(error.reason)}).to_json
    end
  else
    issue = result.issue.not_nil!
    puts jrecord({
      "fixture"       => jstr(id),
      "parser_status" => jstr(status),
      "source_sha256" => jstr(digest),
      "issue"         => jnode("issue", {
        "code"    => jstr(issue.code.to_s),
        "message" => jstr(issue.message),
        "range"   => range_json(issue.range),
      }),
    }).to_json
  end
end
