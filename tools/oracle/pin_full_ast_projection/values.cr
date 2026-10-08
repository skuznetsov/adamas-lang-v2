module PinFullAstProjection
  def self.encode_value(value : Nil, context : ProjectionContext, path : String, declared_type : String) : Json
    j(nil)
  end

  def self.encode_value(value : String, context : ProjectionContext, path : String, declared_type : String) : Json
    j(value)
  end

  def self.encode_value(value : Bool, context : ProjectionContext, path : String, declared_type : String) : Json
    j(value)
  end

  def self.encode_value(value : Int32, context : ProjectionContext, path : String, declared_type : String) : Json
    j(value)
  end

  def self.encode_value(value : Char, context : ProjectionContext, path : String, declared_type : String) : Json
    object({
      "$char" => j(value.ord),
    })
  end

  def self.encode_value(value : Crystal::ASTNode, context : ProjectionContext, path : String, declared_type : String) : Json
    context.ref_ast(value)
  end

  def self.encode_value(value : Crystal::VirtualFile, context : ProjectionContext, path : String, declared_type : String) : Json
    context.ref_virtual_file(value)
  end

  def self.encode_value(value : Array(T), context : ProjectionContext, path : String, declared_type : String) : Json forall T
    items = JsonArray.new
    value.each_with_index do |item, index|
      items << encode_value(item, context, "#{path}[#{index}]", declared_type)
    end
    object({
      "$sequence" => j(declared_type),
      "items"     => array(items),
    })
  end

  def self.encode_value(value : Hash(K, V), context : ProjectionContext, path : String, declared_type : String) : Json forall K, V
    entries = JsonArray.new
    ordinal = 0
    value.each do |key, item|
      entries << object({
        "key"   => encode_value(key, context, "#{path}.entries[#{ordinal}].key", "Hash key from #{declared_type}"),
        "value" => encode_value(item, context, "#{path}.entries[#{ordinal}].value", "Hash value from #{declared_type}"),
      })
      ordinal += 1
    end
    object({
      "$map"   => j(declared_type),
      "entries" => array(entries),
    })
  end

  def self.encode_value(value : Crystal::HashLiteral::Entry, context : ProjectionContext, path : String, declared_type : String) : Json
    fields = JsonArray.new
    fields << field("key", encode_value(value.key, context, "#{path}.key", "ASTNode"))
    fields << field("value", encode_value(value.value, context, "#{path}.value", "ASTNode"))
    object({
      "$record" => j("Crystal::HashLiteral::Entry"),
      "fields"  => array(fields),
    })
  end

  def self.encode_value(value : Crystal::NamedTupleLiteral::Entry, context : ProjectionContext, path : String, declared_type : String) : Json
    fields = JsonArray.new
    fields << field("key", encode_value(value.key, context, "#{path}.key", "String"))
    fields << field("value", encode_value(value.value, context, "#{path}.value", "ASTNode"))
    object({
      "$record" => j("Crystal::NamedTupleLiteral::Entry"),
      "fields"  => array(fields),
    })
  end

  # A catch-all is intentionally an error. In particular it must not call
  # to_s/inspect, drop a field, or turn an unknown runtime value into null.
  def self.encode_value(value, context : ProjectionContext, path : String, declared_type : String) : Json
    raise ProjectionUnsupported.new(path, "unclassified runtime value #{value.class.name} for getter type #{declared_type}")
  end
end
module PinFullAstProjection
  SCHEMA_MAP_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"

  def self.encode_value(value : Crystal::Expressions::Keyword, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_i
    name = case raw
            when 0 then "None"
            when 1 then "Paren"
            when 2 then "Begin"
            else
              raise ProjectionUnsupported.new(path, "unknown enum value #{raw} for #{declared_type}")
            end
    object({
      "$enum" => j("Crystal::Expressions::Keyword"),
      "declared_type" => j(declared_type),
      "name" => j(name),
      "value" => j(raw),
    })
  end

  def self.encode_value(value : Crystal::NumberKind, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_i
    name = case raw
            when 0 then "I8"
            when 1 then "I16"
            when 2 then "I32"
            when 3 then "I64"
            when 4 then "I128"
            when 5 then "U8"
            when 6 then "U16"
            when 7 then "U32"
            when 8 then "U64"
            when 9 then "U128"
            when 10 then "F32"
            when 11 then "F64"
            else
              raise ProjectionUnsupported.new(path, "unknown enum value #{raw} for #{declared_type}")
            end
    object({
      "$enum" => j("Crystal::NumberKind"),
      "declared_type" => j(declared_type),
      "name" => j(name),
      "value" => j(raw),
    })
  end

  def self.encode_value(value : Crystal::Generic::Suffix, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_i
    name = case raw
            when 0 then "None"
            when 1 then "Question"
            when 2 then "Asterisk"
            when 3 then "Bracket"
            else
              raise ProjectionUnsupported.new(path, "unknown enum value #{raw} for #{declared_type}")
            end
    object({
      "$enum" => j("Crystal::Generic::Suffix"),
      "declared_type" => j(declared_type),
      "name" => j(name),
      "value" => j(raw),
    })
  end

  def self.encode_value(value : Crystal::Visibility, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_i
    name = case raw
            when 0 then "Public"
            when 1 then "Protected"
            when 2 then "Private"
            else
              raise ProjectionUnsupported.new(path, "unknown enum value #{raw} for #{declared_type}")
            end
    object({
      "$enum" => j("Crystal::Visibility"),
      "declared_type" => j(declared_type),
      "name" => j(name),
      "value" => j(raw),
    })
  end

  def self.encode_value(value : Crystal::Token::Kind, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_i
    name = case raw
            when 0 then "EOF"
            when 1 then "SPACE"
            when 2 then "NEWLINE"
            when 3 then "IDENT"
            when 4 then "CONST"
            when 5 then "INSTANCE_VAR"
            when 6 then "CLASS_VAR"
            when 7 then "CHAR"
            when 8 then "STRING"
            when 9 then "SYMBOL"
            when 10 then "NUMBER"
            when 11 then "UNDERSCORE"
            when 12 then "COMMENT"
            when 13 then "DELIMITER_START"
            when 14 then "DELIMITER_END"
            when 15 then "STRING_ARRAY_START"
            when 16 then "INTERPOLATION_START"
            when 17 then "SYMBOL_ARRAY_START"
            when 18 then "STRING_ARRAY_END"
            when 19 then "GLOBAL"
            when 20 then "GLOBAL_MATCH_DATA_INDEX"
            when 21 then "MAGIC_DIR"
            when 22 then "MAGIC_END_LINE"
            when 23 then "MAGIC_FILE"
            when 24 then "MAGIC_LINE"
            when 25 then "MACRO_LITERAL"
            when 26 then "MACRO_EXPRESSION_START"
            when 27 then "MACRO_CONTROL_START"
            when 28 then "MACRO_VAR"
            when 29 then "MACRO_END"
            when 30 then "OP_BANG"
            when 31 then "OP_BANG_EQ"
            when 32 then "OP_BANG_TILDE"
            when 33 then "OP_DOLLAR_QUESTION"
            when 34 then "OP_DOLLAR_TILDE"
            when 35 then "OP_PERCENT"
            when 36 then "OP_PERCENT_EQ"
            when 37 then "OP_PERCENT_RCURLY"
            when 38 then "OP_AMP"
            when 39 then "OP_AMP_AMP"
            when 40 then "OP_AMP_AMP_EQ"
            when 41 then "OP_AMP_STAR"
            when 42 then "OP_AMP_STAR_STAR"
            when 43 then "OP_AMP_STAR_EQ"
            when 44 then "OP_AMP_PLUS"
            when 45 then "OP_AMP_PLUS_EQ"
            when 46 then "OP_AMP_MINUS"
            when 47 then "OP_AMP_MINUS_EQ"
            when 48 then "OP_AMP_EQ"
            when 49 then "OP_LPAREN"
            when 50 then "OP_RPAREN"
            when 51 then "OP_STAR"
            when 52 then "OP_STAR_STAR"
            when 53 then "OP_STAR_STAR_EQ"
            when 54 then "OP_STAR_EQ"
            when 55 then "OP_PLUS"
            when 56 then "OP_PLUS_EQ"
            when 57 then "OP_COMMA"
            when 58 then "OP_MINUS"
            when 59 then "OP_MINUS_EQ"
            when 60 then "OP_MINUS_GT"
            when 61 then "OP_PERIOD"
            when 62 then "OP_PERIOD_PERIOD"
            when 63 then "OP_PERIOD_PERIOD_PERIOD"
            when 64 then "OP_SLASH"
            when 65 then "OP_SLASH_SLASH"
            when 66 then "OP_SLASH_SLASH_EQ"
            when 67 then "OP_SLASH_EQ"
            when 68 then "OP_COLON"
            when 69 then "OP_COLON_COLON"
            when 70 then "OP_SEMICOLON"
            when 71 then "OP_LT"
            when 72 then "OP_LT_LT"
            when 73 then "OP_LT_LT_EQ"
            when 74 then "OP_LT_EQ"
            when 75 then "OP_LT_EQ_GT"
            when 76 then "OP_EQ"
            when 77 then "OP_EQ_EQ"
            when 78 then "OP_EQ_EQ_EQ"
            when 79 then "OP_EQ_GT"
            when 80 then "OP_EQ_TILDE"
            when 81 then "OP_GT"
            when 82 then "OP_GT_EQ"
            when 83 then "OP_GT_GT"
            when 84 then "OP_GT_GT_EQ"
            when 85 then "OP_QUESTION"
            when 86 then "OP_AT_LSQUARE"
            when 87 then "OP_LSQUARE"
            when 88 then "OP_LSQUARE_RSQUARE"
            when 89 then "OP_LSQUARE_RSQUARE_EQ"
            when 90 then "OP_LSQUARE_RSQUARE_QUESTION"
            when 91 then "OP_RSQUARE"
            when 92 then "OP_CARET"
            when 93 then "OP_CARET_EQ"
            when 94 then "OP_GRAVE"
            when 95 then "OP_LCURLY"
            when 96 then "OP_LCURLY_PERCENT"
            when 97 then "OP_LCURLY_LCURLY"
            when 98 then "OP_BAR"
            when 99 then "OP_BAR_EQ"
            when 100 then "OP_BAR_BAR"
            when 101 then "OP_BAR_BAR_EQ"
            when 102 then "OP_RCURLY"
            when 103 then "OP_TILDE"
            else
              raise ProjectionUnsupported.new(path, "unknown enum value #{raw} for #{declared_type}")
            end
    object({
      "$enum" => j("Crystal::Token::Kind"),
      "declared_type" => j(declared_type),
      "name" => j(name),
      "value" => j(raw),
    })
  end

  def self.encode_value(value : Regex::Options, context : ProjectionContext, path : String, declared_type : String) : Json
    raw = value.to_u64
    known_mask = 6980118591_u64
    if raw & ~known_mask != 0_u64
      raise ProjectionUnsupported.new(path, "unknown flag bit in #{declared_type}: #{raw}")
    end
    names = JsonArray.new
    names << j("IGNORE_CASE") if raw & 1_u64 == 1_u64
    names << j("MULTILINE") if raw & 6_u64 == 6_u64
    names << j("MULTILINE_ONLY") if raw & 4_u64 == 4_u64
    names << j("DOTALL") if raw & 2_u64 == 2_u64
    names << j("EXTENDED") if raw & 8_u64 == 8_u64
    names << j("ANCHORED") if raw & 16_u64 == 16_u64
    names << j("DOLLAR_ENDONLY") if raw & 32_u64 == 32_u64
    names << j("FIRSTLINE") if raw & 262144_u64 == 262144_u64
    names << j("UTF_8") if raw & 2048_u64 == 2048_u64
    names << j("NO_UTF8_CHECK") if raw & 8192_u64 == 8192_u64
    names << j("DUPNAMES") if raw & 524288_u64 == 524288_u64
    names << j("UCP") if raw & 536870912_u64 == 536870912_u64
    names << j("ENDANCHORED") if raw & 2147483648_u64 == 2147483648_u64
    names << j("NO_UTF_CHECK") if raw & 8192_u64 == 8192_u64
    names << j("MATCH_INVALID_UTF") if raw & 4294967296_u64 == 4294967296_u64
    object({
      "$enum" => j("Regex::Options"),
      "declared_type" => j(declared_type),
      "names" => array(names),
      "value" => j(raw.to_i64),
    })
  end

end
