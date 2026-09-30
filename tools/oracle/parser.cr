require "base64"
require "json"
require "set"
require "compiler/crystal/syntax"

PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"

alias JsonValue = JSON::Any
alias JsonObject = Hash(String, JsonValue)
alias JsonArray = Array(JsonValue)

class ProjectionUnsupported < Exception
end

def json_value(value : String) : JsonValue
  JsonValue.new(value)
end

def json_value(value : Nil) : JsonValue
  JsonValue.new(nil)
end

def json_value(value : Bool) : JsonValue
  JsonValue.new(value)
end

def json_value(value : Int) : JsonValue
  JsonValue.new(value.to_i64)
end

def json_array(values : Array(JsonValue)) : JsonValue
  JsonValue.new(values)
end

def json_object(values : Hash(String, JsonValue)) : JsonValue
  JsonValue.new(values)
end

def optional_bool_field(object : JsonValue, key : String, default : Bool) : Bool
  value = object.as_h[key]?
  value ? value.as_bool : default
end

def project(node : Crystal::ASTNode) : JsonValue
  result = JsonObject.new
  case node
  when Crystal::Call
    # Parentheses are intentionally normalized away as formatting. Other
    # Call fields below can alter call semantics or retained source metadata.
    if node.block || node.block_arg || node.named_args || node.global? ||
       node.expansion? || node.args_in_brackets? || node.doc ||
       node.visibility != Crystal::Visibility::Public
      raise ProjectionUnsupported.new
    end
    result["node"] = json_value("Call")
    if receiver = node.obj
      result["obj"] = project(receiver)
    end
    result["name"] = json_value(node.name)
    result["args"] = json_array(node.args.map { |arg| project(arg) }) unless node.args.empty?
  when Crystal::NumberLiteral
    result["node"] = json_value("NumberLiteral")
    result["value"] = json_value(node.value)
    result["kind"] = json_value(node.kind.to_s.downcase)
  when Crystal::RegexLiteral
    raise ProjectionUnsupported.new unless node.options == Regex::CompileOptions::None
    result["node"] = json_value("RegexLiteral")
    result["value"] = project(node.value)
  when Crystal::StringLiteral
    result["node"] = json_value("StringLiteral")
    result["value"] = json_value(node.value)
  when Crystal::Var
    result["node"] = json_value("Var")
    result["name"] = json_value(node.name)
  when Crystal::Expressions
    # Parenthesized expressions are intentionally normalized away, but block
    # wrappers carry syntax that this projection does not represent.
    unless node.keyword.none? || node.keyword.paren?
      raise ProjectionUnsupported.new
    end
    result["node"] = json_value("Expressions")
    result["expressions"] = json_array(node.expressions.map { |expression| project(expression) })
  when Crystal::Assign
    result["node"] = json_value("Assign")
    result["target"] = project(node.target)
    result["value"] = project(node.value)
  when Crystal::TypeDeclaration
    raise ProjectionUnsupported.new if node.value
    result["node"] = json_value("TypeDeclaration")
    result["var"] = project(node.var)
    result["declared_type"] = project(node.declared_type)
  when Crystal::Path
    raise ProjectionUnsupported.new if node.global? || node.visibility != Crystal::Visibility::Public
    result["node"] = json_value("Path")
    result["names"] = json_array(node.names.map { |name| json_value(name) })
  when Crystal::SymbolLiteral
    result["node"] = json_value("SymbolLiteral")
    result["value"] = json_value(node.value)
  when Crystal::Nop
    result["node"] = json_value("Nop")
  else
    raise ProjectionUnsupported.new
  end
  json_object(result)
end

def utf8_width(first_byte : UInt8) : Int32
  if first_byte < 0x80
    1
  elsif first_byte & 0xE0 == 0xC0
    2
  elsif first_byte & 0xF0 == 0xE0
    3
  elsif first_byte & 0xF8 == 0xF0
    4
  else
    1
  end
end

def byte_offset(source : String, target_line : Int32, target_column : Int32) : Int32?
  offset = 0
  line = 1
  column = 1
  while offset < source.bytesize
    return offset if line == target_line && column == target_column

    current = source.byte_at(offset)
    if current == '\r'.ord && source.byte_at?(offset + 1) == '\n'.ord
      offset += 2
      line += 1
      column = 1
    elsif current == '\n'.ord
      offset += 1
      line += 1
      column = 1
    else
      offset += utf8_width(current)
      column += 1
    end
  end
  offset if line == target_line && column == target_column
end

def location_json(node : Crystal::ASTNode, source : String) : JsonValue?
  start_location = node.location
  end_location = node.end_location
  return nil unless start_location && end_location

  result = JsonObject.new
  result["start"] = json_array([json_value(start_location.line_number), json_value(start_location.column_number)])
  result["end"] = json_array([json_value(end_location.line_number), json_value(end_location.column_number)])
  if start_offset = byte_offset(source, start_location.line_number, start_location.column_number)
    result["byte_start"] = json_value(start_offset)
  end
  if end_offset = byte_offset(source, end_location.line_number, end_location.column_number + 1)
    result["byte_end_exclusive"] = json_value(end_offset)
  end
  json_object(result)
end

def source_for(fixture : JsonValue) : String
  if encoded = fixture.as_h["source_b64"]?
    Base64.decode_string(encoded.as_s)
  else
    fixture["source"].as_s
  end
end

def context_for(fixture : JsonValue) : JsonValue
  scopes = if raw_scopes = fixture.as_h["var_scopes"]?
             raw_scopes.as_a.map do |scope|
               scope.as_a.map { |name| name.as_s.dup }
             end
           else
             [[] of String]
           end
  context = JsonObject.new
  context["filename"] = json_value(fixture["id"].as_s)
  context["initial_var_scopes"] = json_array(scopes.map do |scope|
    json_array(scope.map { |name| json_value(name) })
  end)
  requested = fixture.as_h["context"]? || JsonValue.new(JsonObject.new)
  context["capture_location"] = json_value(optional_bool_field(requested, "capture_location", false))
  json_object(context)
end

def scopes_for(context : JsonValue) : Array(Set(String))
  context.as_h["initial_var_scopes"].as_a.map do |scope|
    Set(String).new(scope.as_a.map(&.as_s.dup))
  end
end

def main
  Base64.decode_string(ARGV[0]).lines.each do |line|
    fixture = JSON.parse(line)
    fixture_id = fixture["id"].as_s
    source = source_for(fixture)
    context = context_for(fixture)
    output = JsonObject.new
    output["schema"] = json_value(1)
    output["pin"] = json_value(PIN)
    output["id"] = json_value(fixture_id)
    output["context"] = context

    begin
      parser = Crystal::Parser.new(source, nil, scopes_for(context))
      parser.filename = fixture_id
      ast = parser.parse
      projected = project(ast)
      output["status"] = json_value("accepted")
      output["ast"] = projected
      if context["capture_location"].as_bool
        if location = location_json(ast, source)
          output["location"] = location
        end
      end
    rescue ProjectionUnsupported
      output["status"] = json_value("unsupported_projection")
    rescue ex : Crystal::SyntaxException
      output["status"] = json_value("rejected")
      diagnostic = JsonObject.new
      diagnostic["kind"] = json_value("Crystal::SyntaxException")
      diagnostic["message"] = json_value(ex.message || "")
      diagnostic["line"] = json_value(ex.line_number)
      diagnostic["column"] = json_value(ex.column_number)
      diagnostic["byte_offset"] = json_value(byte_offset(source, ex.line_number, ex.column_number))
      output["diagnostic"] = json_object(diagnostic)
    rescue ex : InvalidByteSequenceError
      output["status"] = json_value("rejected")
      diagnostic = JsonObject.new
      diagnostic["kind"] = json_value("InvalidByteSequenceError")
      diagnostic["message"] = json_value(ex.message || "")
      output["diagnostic"] = json_object(diagnostic)
    end

    puts json_object(output).to_json
  end
end

main
