require "base64"
require "json"
require "compiler/crystal/syntax"

PIN = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"

alias JsonValue = JSON::Any
alias JsonObject = Hash(String, JsonValue)
alias JsonArray = Array(JsonValue)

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

def bool_field(object : JsonValue, key : String, default : Bool) : Bool
  value = object.as_h[key]?
  value ? value.as_bool : default
end

def token_kind(token : Crystal::Token) : String
  token.type.inspect.split("::").last
end

record TokenSnapshot,
  kind : String,
  value : String?,
  value_kind : String,
  line : Int32,
  column : Int32,
  source_byte_start : Int32,
  source_byte_end : Int32,
  token_start : Int32 do
  def self.capture(token : Crystal::Token, source_byte_start : Int32, source_byte_end : Int32)
    value, value_kind = case raw = token.value
                        when String
                          {raw.dup, "string"}
                        when Crystal::Keyword
                          {raw.to_s, "keyword"}
                        when Char
                          {raw.to_s, "char"}
                        else
                          {nil, "nil"}
                        end
    new(token_kind(token), value, value_kind, token.line_number, token.column_number, source_byte_start, source_byte_end, token.start)
  end
end

def append_snapshot(
  lexer : Crystal::Lexer,
  snapshots : Array(TokenSnapshot),
  source_byte_start : Int32,
) : Bool
  lexer.next_token
  snapshot = TokenSnapshot.capture(lexer.token, source_byte_start, lexer.current_pos)
  snapshots << snapshot
  snapshot.kind == "EOF"
end

def location_json(snapshot : TokenSnapshot) : JsonValue
  json_array([json_value(snapshot.line), json_value(snapshot.column)])
end

def main
  Base64.decode_string(ARGV[0]).lines.each do |line|
    fixture = JSON.parse(line)
    fixture_hash = fixture.as_h
    fixture_id = fixture["id"].as_s
    source = fixture["source"].as_s
    context = fixture_hash["context"]? || JsonValue.new(JsonObject.new)
    rewind = fixture_hash["rewind_wants_symbol"]?.try(&.as_a.map(&.as_bool)) || [] of Bool

    lexer = Crystal::Lexer.new(source)
    lexer.comments_enabled = bool_field(context, "comments_enabled", false)
    lexer.count_whitespace = bool_field(context, "count_whitespace", false)
    lexer.wants_symbol = bool_field(context, "wants_symbol", true)
    lexer.slash_is_regex = bool_field(context, "slash_is_regex", true)

    snapshots = [] of TokenSnapshot
    if fixture_id == "colon_mode_same_byte"
      append_snapshot(lexer, snapshots, lexer.current_pos)
      rewind.each do |wants_symbol|
        lexer.current_pos = 0
        lexer.wants_symbol = wants_symbol
        append_snapshot(lexer, snapshots, lexer.current_pos)
      end
    else
      loop do
        start = lexer.current_pos
        break if append_snapshot(lexer, snapshots, start)
      end
    end

    output = JsonObject.new
    output["schema"] = json_value(1)
    output["pin"] = json_value(PIN)
    output["id"] = json_value(fixture_id)
    normalized_context = JsonObject.new
    normalized_context["comments_enabled"] = json_value(lexer.comments_enabled?)
    normalized_context["count_whitespace"] = json_value(lexer.count_whitespace?)
    normalized_context["wants_symbol"] = json_value(bool_field(context, "wants_symbol", true))
    normalized_context["slash_is_regex"] = json_value(bool_field(context, "slash_is_regex", true))
    normalized_context["rewind_wants_symbol"] = json_array(rewind.map { |flag| json_value(flag) })
    output["context"] = json_object(normalized_context)

    if fixture_id == "keyword_inventory"
      keywords = [] of JsonValue
      value_kinds = [] of JsonValue
      snapshots.each do |snapshot|
        if snapshot.value_kind == "keyword"
          keywords << json_value(snapshot.value.not_nil!)
          value_kinds << json_value(snapshot.value_kind)
        end
      end
      output["keywords"] = json_array(keywords)
      output["keyword_value_kinds"] = json_array(value_kinds)
    else
      output["kinds"] = json_array(snapshots.map { |snapshot| json_value(snapshot.kind) })
      output["values"] = json_array(snapshots.map { |snapshot| json_value(snapshot.value) })
      output["value_kinds"] = json_array(snapshots.map { |snapshot| json_value(snapshot.value_kind) })
      unless fixture_id == "colon_mode_same_byte"
        output["locations"] = json_array(snapshots.map { |snapshot| location_json(snapshot) })
      end
    end

    if fixture_id == "whitespace_lf_crlf"
      reader_runs = [] of JsonValue
      snapshots.each do |snapshot|
        next unless snapshot.kind.in?("SPACE", "NEWLINE")
        reader_runs << json_value(source.byte_slice(snapshot.source_byte_start, snapshot.source_byte_end - snapshot.source_byte_start))
      end
      output["reader_runs"] = json_array(reader_runs)
    end

    if fixture_id == "colon_mode_same_byte"
      output["source_byte_start"] = json_array(snapshots.map { |snapshot| json_value(snapshot.source_byte_start) })
    end

    if fixture_id == "token_start_branches"
      starts = [] of JsonValue
      snapshots.each do |snapshot|
        if snapshot.kind.in?("OP_PLUS", "OP_MINUS")
          starts << json_array([json_value(snapshot.token_start), json_value(snapshot.source_byte_start)])
        end
      end
      output["token_starts"] = json_array(starts)
    end

    puts json_object(output).to_json
  end
end

main
