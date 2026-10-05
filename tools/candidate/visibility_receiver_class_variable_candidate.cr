require "json"
require "digest/sha256"
require "set"
require "../../src/adamas_v2"

private EXPECTED_CORPUS_SHA256          = "bb8ec59fd83d776f91c7475295a7e986d1ab49dd3ae665c85be19431b64f0988"
private EXPECTED_CASE_COUNT             =      17
private EXPECTED_AST_SELECTOR_COUNT     =       8
private EXPECTED_AGGREGATE_SOURCE_BYTES =   4_040
private MAX_SOURCE_BYTES                =  65_536
private MAX_AGGREGATE_SOURCE_BYTES      = 524_288
private SOURCE_CLOSURE_PROFILE          = "visibility-receiver-class-variable-source-v1"
private SOURCE_CLOSURE_MANIFEST_SHA256  = "5ad7deccb38afc44451aea1f75cfe82fd7167e0d5c5f00e0c3edc0de5ad7b815"
private SOURCE_CLOSURE_SHA256           = "0cecb4b926e41d3c28a7121c16b0d8eef36b0e478a54f50e2e402e9f183ef475"
private SOURCE_UNIT_COUNT               = 59

private EXPECTED_IDS = [
  "node_ref_full_source_status",
  "issue_nonce_exact_visible_receiver_call_block",
  "issue_nonce_minimal_visible_receiver_call_block",
  "private_class_direct_method_classvar_opassign",
  "private_class_direct_method_local_rhs_classvar_opassign",
  "protected_module_call_block_classvar_opassign",
  "private_class_call_block_local_rhs_classvar_opassign",
  "protected_class_nested_call_blocks_classvar_opassign",
  "direct_class_self_call_block_control",
  "ordinary_private_receiver_free_method_block_opassign",
  "ordinary_private_receiver_free_method_direct_opassign",
  "ordinary_private_method_body_self",
  "wrapped_receiver_method_body_self",
  "top_level_visibility_receiver",
  "wrapped_receiver_classvar_opassign_in_argument",
  "wrapped_receiver_call_block_ivar_assignment",
  "wrapped_nonself_receiver_method",
]

private EXPECTED_AST_IDS = Set{
  "issue_nonce_exact_visible_receiver_call_block",
  "issue_nonce_minimal_visible_receiver_call_block",
  "private_class_direct_method_classvar_opassign",
  "private_class_direct_method_local_rhs_classvar_opassign",
  "protected_module_call_block_classvar_opassign",
  "private_class_call_block_local_rhs_classvar_opassign",
  "protected_class_nested_call_blocks_classvar_opassign",
  "direct_class_self_call_block_control",
}

private def emit_span(json : JSON::Builder, span : AdamasV2::SourceSpan) : Nil
  json.array do
    json.number(span.start_byte)
    json.number(span.end_byte)
  end
end

private def emit_node(json : JSON::Builder, tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : Nil
  node = tree.resolve(ref)
  json.object do
    json.field "ref", ref.index
    json.field "kind", node.kind.to_s
    json.field "span" { emit_span(json, node.span) }

    if name = node.name
      json.field "name", name
    end
    if value = node.value
      json.field "value", value
    end
    if call_form = node.call_form
      json.field "call_form", call_form.to_s
    end
    if name_span = node.name_span
      json.field "name_span" { emit_span(json, name_span) }
    end
    json.field "path_is_absolute", node.path_is_absolute
    json.field "is_struct", node.is_struct
    json.field "is_abstract", node.is_abstract
    if visibility = node.visibility
      json.field "visibility", visibility.to_s
    end
    if end_span = node.end_span
      json.field "end_span" { emit_span(json, end_span) }
    end
    if literal = node.integer_literal
      json.field "integer_literal" do
        json.object do
          json.field "kind", literal.kind.to_s
          json.field "raw_spelling", literal.raw_spelling
          json.field "value", literal.value
        end
      end
    end

    json.field "children" do
      json.array do
        node.children.each do |child|
          emit_node(json, tree, child)
        end
      end
    end
  end
end

private def require_object_keys(value : JSON::Any, expected : Array(String), label : String) : Nil
  actual = value.as_h.keys.sort
  unless actual == expected.sort
    raise "#{label} keys changed: #{actual.inspect}"
  end
end

private def validate_corpus(path : String) : Tuple(JSON::Any, Array(JSON::Any))
  bytes = File.read(path).to_slice
  observed_sha256 = Digest::SHA256.hexdigest(bytes)
  unless observed_sha256 == EXPECTED_CORPUS_SHA256
    raise "candidate corpus digest mismatch: expected #{EXPECTED_CORPUS_SHA256}, found #{observed_sha256}"
  end

  corpus = JSON.parse(String.new(bytes))
  require_object_keys(
    corpus,
    [
      "aggregate_source_bytes", "ast_case_count", "case_count", "cases",
      "maximum_aggregate_source_bytes", "maximum_source_bytes", "oracle", "profile",
      "schema", "source_encoding", "status", "status_semantics",
    ],
    "corpus",
  )
  unless corpus["schema"].as_i == 1 &&
         corpus["profile"].as_s == "visibility-receiver-classvar-opassign-pin-probe-v1" &&
         corpus["status"].as_s == "PROPOSED; no Pin row has been run" &&
         corpus["source_encoding"].as_s == "ASCII" &&
         corpus["case_count"].as_i == EXPECTED_CASE_COUNT &&
         corpus["ast_case_count"].as_i == EXPECTED_AST_SELECTOR_COUNT &&
         corpus["aggregate_source_bytes"].as_i == EXPECTED_AGGREGATE_SOURCE_BYTES &&
         corpus["maximum_source_bytes"].as_i == MAX_SOURCE_BYTES &&
         corpus["maximum_aggregate_source_bytes"].as_i == MAX_AGGREGATE_SOURCE_BYTES
    raise "candidate corpus profile, count, status, or cap changed"
  end

  pin = corpus["oracle"]
  require_object_keys(pin, ["ast_sha256", "binary_sha256", "commit", "parser_sha256", "tree", "version"], "corpus Pin")
  unless pin["version"].as_s == "1.21.1" &&
         pin["commit"].as_s == "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef" &&
         pin["tree"].as_s == "730a7bb495489de56f9d9681e2f6fbcf86d64794" &&
         pin["parser_sha256"].as_s == "547b3bf3e290716bd69938572bf02ad1534b4e2bd28701570fd0e547f5bde0b8" &&
         pin["ast_sha256"].as_s == "4d66c0ea89fed790eae6955a810633c446ab9fc3a5e277785b6a83ee6582a912" &&
         pin["binary_sha256"].as_s == "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
    raise "candidate corpus Pin identity changed"
  end

  cases = corpus["cases"].as_a
  unless cases.size == EXPECTED_CASE_COUNT
    raise "candidate corpus row count changed"
  end
  total = 0
  observed_ast_ids = Set(String).new
  cases.each_with_index do |row, index|
    require_object_keys(
      row,
      ["ast_capture", "candidate_contract", "group", "id", "pin_status", "purpose", "source", "source_bytes", "source_sha256"],
      "corpus row #{index}",
    )
    row_id = row["id"].as_s
    unless row_id == EXPECTED_IDS[index]
      raise "candidate corpus row order changed at index #{index}"
    end
    source = row["source"].as_s
    source.each_byte do |byte|
      raise "candidate source is not strict ASCII: #{row_id}" if byte > 0x7f
    end
    source_bytes = source.bytesize
    source_sha256 = Digest::SHA256.hexdigest(source.to_slice)
    unless row["pin_status"].as_s == "unmeasured" &&
           row["source_bytes"].as_i == source_bytes &&
           row["source_sha256"].as_s == source_sha256
      raise "candidate corpus source identity changed: #{row_id}"
    end
    raise "candidate source exceeds 65,536 bytes: #{row_id}" if source_bytes > MAX_SOURCE_BYTES
    if row["ast_capture"].as_bool
      observed_ast_ids << row_id
    end
    total += source_bytes
  end
  unless observed_ast_ids == EXPECTED_AST_IDS && total == EXPECTED_AGGREGATE_SOURCE_BYTES && total <= MAX_AGGREGATE_SOURCE_BYTES
    raise "candidate corpus selector roster or aggregate source size changed"
  end

  {corpus, cases}
end

private def emit_case(
  json : JSON::Builder,
  row : JSON::Any,
  source_sha256 : String,
  result : AdamasV2::ParseResult,
) : Nil
  selected = row["ast_capture"].as_bool
  source_bytes = row["source_bytes"].as_i
  row_id = row["id"].as_s

  json.object do
    json.field "id", row_id
    json.field "source_sha256", source_sha256
    json.field "source_bytes", source_bytes
    json.field "candidate_status", result.status.to_s
    json.field "diagnostic" do
      if issue = result.issue
        issue.range.validate_for!(result.revision)
        json.object do
          json.field "code", issue.code.to_s
          json.field "message", issue.message
          json.field "range" do
            json.object do
              json.field "start_byte", issue.range.start_byte
              json.field "end_byte", issue.range.end_byte
            end
          end
        end
      else
        json.null
      end
    end
    json.field "candidate_ast" do
      if selected && result.status.complete?
        tree = result.tree || raise "Complete candidate result omitted its tree: #{row_id}"
        unless tree.revision.id == result.revision.id
          raise "candidate tree revision differs from ParseResult revision: #{row_id}"
        end
        json.object do
          json.field "source_sha256", source_sha256
          json.field "node_count", tree.nodes.size
          json.field "root" do
            emit_node(json, tree, tree.root)
          end
        end
      else
        json.null
      end
    end
  end
end

corpus_path = ARGV[0]? || raise "expected sealed 17-row candidate corpus path"
raise "unexpected candidate emitter arguments" unless ARGV.size == 1
corpus, cases = validate_corpus(corpus_path)
results = [] of Tuple(JSON::Any, String, AdamasV2::ParseResult)

cases.each do |row|
  row_id = row["id"].as_s
  source = row["source"].as_s
  source_sha256 = row["source_sha256"].as_s
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "visibility-receiver-class-variable-candidate-v1",
      "mem://visibility-receiver-class-variable/#{row_id}",
      "root",
    ),
    source.to_slice,
  )
  result = AdamasV2::Parser.new(revision).parse
  unless result.revision.id == revision.id
    raise "candidate ParseResult is not bound to the parsed source revision: #{row_id}"
  end
  results << {row, source_sha256, result}
end

STDOUT << JSON.build do |json|
  json.object do
    json.field "schema", 1
    json.field "profile", "visibility-receiver-class-variable-candidate-capture-v1"
    json.field "candidate", "AdamasV2"
    json.field "source_closure" do
      json.object do
        json.field "profile", SOURCE_CLOSURE_PROFILE
        json.field "manifest_sha256", SOURCE_CLOSURE_MANIFEST_SHA256
        json.field "closure_sha256", SOURCE_CLOSURE_SHA256
        json.field "source_unit_count", SOURCE_UNIT_COUNT
      end
    end
    json.field "corpus_sha256", EXPECTED_CORPUS_SHA256
    json.field "case_count", EXPECTED_CASE_COUNT
    json.field "ast_selector_count", EXPECTED_AST_SELECTOR_COUNT
    json.field "cases" do
      json.array do
        results.each do |(row, source_sha256, result)|
          emit_case(json, row, source_sha256, result)
        end
      end
    end
  end
end
STDOUT << '\n'
