require "compiler/crystal/syntax"
require "digest/sha256"
require "json"

class ProjectionUnsupported < Exception
  getter reason : String

  def initialize(@reason : String)
    super(@reason)
  end
end

RECORD_SCHEMA   = "common-control-ast-record/v3"
MANIFEST_SCHEMA = "common-control-ast-diff/v2"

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

def normalize_sequence(nodes : Array(Crystal::ASTNode)) : JSON::Any
  case nodes.size
  when 0
    jnode("nop")
  when 1
    normalize(nodes.first)
  else
    jnode("seq", {"items" => jarr(nodes.map { |node| normalize(node) })})
  end
end

def normalize_root(node : Crystal::ASTNode) : JSON::Any
  normalized = normalize(node)
  jnode("root", {"kind" => jstr(normalized["tag"].as_s), "value" => normalized})
end

def append_interpolation_piece(pieces : Array(JSON::Any), piece : JSON::Any) : Nil
  if piece["tag"].as_s == "string"
    text = piece["value"].as_s
    return if text.empty?
    if previous = pieces.last?
      if previous["tag"].as_s == "string"
        pieces.pop
        pieces << jnode("string", {"value" => jstr(previous["value"].as_s + text)})
        return
      end
    end
  end
  pieces << piece
end

def normalize_interpolation(expressions : Array(Crystal::ASTNode)) : JSON::Any
  pieces = [] of JSON::Any
  expressions.each do |expression|
    append_interpolation_piece(pieces, normalize(expression))
  end
  if pieces.all? { |piece| piece["tag"].as_s == "string" }
    return jnode("string", {"value" => jstr(pieces.map { |piece| piece["value"].as_s }.join)})
  end
  jnode("interpolated", {"pieces" => jarr(pieces)})
end

def normalize(node : Crystal::ASTNode) : JSON::Any
  case node
  when Crystal::Nop
    jnode("nop")
  when Crystal::NumberLiteral
    text = node.value
    unless node.kind == Crystal::NumberKind::I32 && canonical_i32_decimal?(text)
      raise ProjectionUnsupported.new("number is outside the unsuffixed decimal i32 subset")
    end
    jnode("number", {"text" => jstr(text), "kind" => jstr("i32")})
  when Crystal::BoolLiteral
    jnode("bool", {"value" => jbool(node.value)})
  when Crystal::Var
    jnode("var", {"name" => jstr(node.name)})
  when Crystal::StringLiteral
    jnode("string", {"value" => jstr(node.value)})
  when Crystal::StringInterpolation
    normalize_interpolation(node.expressions)
  when Crystal::Expressions
    case node.keyword
    when Crystal::Expressions::Keyword::None
      jnode("seq", {"items" => jarr(node.expressions.map { |child| normalize(child) })})
    when Crystal::Expressions::Keyword::Paren
      raise ProjectionUnsupported.new("parenthesized expression has unexpected arity") unless node.expressions.size == 1
      jnode("group", {"value" => normalize(node.expressions.first)})
    else
      raise ProjectionUnsupported.new("unsupported Expressions keyword")
    end
  when Crystal::Call
    unless node.obj.nil? && node.args.empty? && node.block.nil? && node.block_arg.nil? && node.named_args.nil? && !node.global? && !node.expansion? && !node.args_in_brackets? && node.visibility == Crystal::Visibility::Public
      raise ProjectionUnsupported.new("Call is outside the closed zero-argument bare-name subset")
    end
    form = node.has_parentheses? ? "parenthesized_direct" : "implicit"
    jnode("call", {
      "form"     => jstr(form),
      "name"     => jstr(node.name),
      "receiver" => JSON::Any.new(nil),
      "args"     => jarr([] of JSON::Any),
    })
  when Crystal::If
    raise ProjectionUnsupported.new("ternary If is outside this subset") if node.ternary?
    jnode("if", {
      "condition" => normalize(node.cond),
      "then"      => normalize(node.then),
      "else"      => node.else ? normalize(node.else.not_nil!) : jnode("nop"),
    })
  when Crystal::Unless
    jnode("unless", {
      "condition" => normalize(node.cond),
      "then"      => normalize(node.then),
      "else"      => node.else ? normalize(node.else.not_nil!) : jnode("nop"),
    })
  when Crystal::Case
    raise ProjectionUnsupported.new("subjectless or empty Case is outside this subset") if node.cond.nil? || node.whens.empty? || node.exhaustive?
    arms = [] of JSON::Any
    node.whens.each do |arm|
      raise ProjectionUnsupported.new("exhaustive When is outside this subset") if arm.exhaustive?
      arms << jnode("when", {
        "conditions" => jarr(arm.conds.map { |condition| normalize(condition) }),
        "body"       => normalize(arm.body),
      })
    end
    else_value = node.else ? normalize(node.else.not_nil!) : jnode("nop")
    jnode("case", {
      "subject" => normalize(node.cond.not_nil!),
      "whens"   => jarr(arms),
      "else"    => else_value,
    })
  else
    raise ProjectionUnsupported.new("unmapped Pin AST node: #{node.class}")
  end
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

abort "usage: pin_normalized_ast_probe MANIFEST FIXTURE_ROOT" unless ARGV.size == 2
manifest = JSON.parse(File.read(ARGV[0]))
raise "unexpected manifest schema" unless manifest["schema"].as_s == MANIFEST_SCHEMA
rows = manifest["fixtures"].as_a
raise "manifest fixture roster must be nonempty" if rows.empty?
rows.each do |row|
  id, source = authenticated_source(row, ARGV[1])
  digest = Digest::SHA256.hexdigest(source)
  begin
    ast = Crystal::Parser.parse(source)
    begin
      normalized = normalize_root(ast)
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("ast"), "source_sha256" => jstr(digest), "projection_status" => jstr("mapped"), "normalized" => normalized}).to_json
    rescue error : ProjectionUnsupported
      puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("ast"), "source_sha256" => jstr(digest), "projection_status" => jstr("incomparable"), "projection_error" => jstr(error.reason)}).to_json
    end
  rescue error : Crystal::SyntaxException
    puts jrecord({"fixture" => jstr(id), "parser_status" => jstr("syntax_error"), "source_sha256" => jstr(digest), "message" => jstr(error.message || "syntax error"), "line" => JSON::Any.new(error.line_number), "column" => JSON::Any.new(error.column_number)}).to_json
  end
end
