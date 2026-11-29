require "../spec_helper"

private IS_A_RED_FIXTURE_DIR = File.expand_path(
  "fixtures/parser_source_span_full_file",
  __DIR__
)

private def parse_is_a_red_fixture(stem : String)
  source = File.read(File.join(IS_A_RED_FIXTURE_DIR, "#{stem}.cr"))
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-red-#{stem}", "mem://is-a-red/#{stem}", "root"),
    source.to_slice
  )
  {source, AdamasV2::Parser.new(revision).parse}
end

private def expect_complete_is_a_fixture(stem : String, expected_count : Int32)
  source, result = parse_is_a_red_fixture(stem)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  predicates = tree.nodes.select { |node| node.kind.to_s == "IsAPredicate" }
  predicates.size.should eq(expected_count)
  predicates.each do |predicate|
    predicate.children.size.should eq(2)
    start = predicate.span.start_byte.to_i32
    length = (predicate.span.end_byte - predicate.span.start_byte).to_i32
    source.byte_slice(start, length).should contain("is_a?")
  end
  {source, tree, predicates}
end

private def parse_is_a_red_inline(body : String, label : String)
  source = "class IsAPredicateRedControl\n  def check(value : Int32)\n    #{body}\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-red-control-#{label}", "mem://is-a-red/control/#{label}", "root"),
    source.to_slice
  )
  {source, AdamasV2::Parser.new(revision).parse}
end

private def parse_is_a_red_header(method_header : String, label : String)
  source = "class IsAPredicateHeaderGuard\n  #{method_header}\n    1\n  end\nend\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("is-a-red-header-#{label}", "mem://is-a-red/header/#{label}", "root"),
    source.to_slice
  )
  {source, AdamasV2::Parser.new(revision).parse}
end

describe "IsA measured syntax RED draft" do
  it "admits the separately measured parenthesized type forms" do
    _source, tree, predicates = expect_complete_is_a_fixture("is_a_parenthesized_types", 6)
    tree.nodes.count { |node| node.kind.method_def? && node.name == "union" }.should eq(1)
    predicates.map { |node| tree.resolve(node.children[1]).kind.to_s }.should eq(
      ["Path", "Path", "Path", "GenericType", "UnionType", "NilableType"]
    )
  end

  it "admits the separately measured unparenthesized type forms" do
    _source, tree, predicates = expect_complete_is_a_fixture("is_a_unparenthesized_types", 6)
    tree.nodes.count { |node| node.kind.method_def? && node.name == "union" }.should eq(1)
    predicates.map { |node| tree.resolve(node.children[1]).kind.to_s }.should eq(
      ["Path", "Path", "Path", "GenericType", "UnionType", "NilableType"]
    )
  end

  it "admits recursive generic and grouped IsA targets through the receiver type slot" do
    nested_source, nested_result = parse_is_a_red_inline(
      "value.is_a?(Array(Array(Int32)))", "nested-generic-parenthesized"
    )
    nested_result.status.should eq(AdamasV2::ParseStatus::Complete), nested_result.issue.try(&.message)
    nested_tree = nested_result.tree.not_nil!
    nested_predicate = nested_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    outer_array = nested_tree.resolve(nested_predicate.children[1])
    outer_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    inner_array = nested_tree.resolve(outer_array.children[1])
    inner_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    nested_tree.resolve(inner_array.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(nested_tree.revision.bytes[outer_array.span.start_byte.to_i...outer_array.span.end_byte.to_i])
      .should eq("Array(Array(Int32))")
    String.new(nested_tree.revision.bytes[inner_array.span.start_byte.to_i...inner_array.span.end_byte.to_i])
      .should eq("Array(Int32)")
    nested_source.should contain("value.is_a?(Array(Array(Int32)))")

    union_source, union_result = parse_is_a_red_inline(
      "value.is_a?(Array(Int32 | String))", "union-generic-parenthesized"
    )
    union_result.status.should eq(AdamasV2::ParseStatus::Complete), union_result.issue.try(&.message)
    union_tree = union_result.tree.not_nil!
    union_predicate = union_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    array = union_tree.resolve(union_predicate.children[1])
    array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    union = union_tree.resolve(array.children[1])
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.children.map { |child| union_tree.resolve(child).kind }
      .should eq([AdamasV2::SyntaxNodeKind::Path, AdamasV2::SyntaxNodeKind::Path])
    String.new(union_tree.revision.bytes[union.span.start_byte.to_i...union.span.end_byte.to_i])
      .should eq("Int32 | String")
    union_source.should contain("value.is_a?(Array(Int32 | String))")

    grouped_source, grouped_result = parse_is_a_red_inline(
      "value.is_a?((Int32 | String))", "grouped-root-parenthesized"
    )
    grouped_result.status.should eq(AdamasV2::ParseStatus::Complete), grouped_result.issue.try(&.message)
    grouped_tree = grouped_result.tree.not_nil!
    grouped_predicate = grouped_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    grouped = grouped_tree.resolve(grouped_predicate.children[1])
    grouped.kind.should eq(AdamasV2::SyntaxNodeKind::GroupedType)
    grouped_union = grouped_tree.resolve(grouped.children.first)
    grouped_union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    String.new(grouped_tree.revision.bytes[grouped.span.start_byte.to_i...grouped.span.end_byte.to_i])
      .should eq("(Int32 | String)")
    grouped_source.should contain("value.is_a?((Int32 | String))")
  end

  it "keeps recursive targets on the separate unparenthesized union-type route" do
    source, result = parse_is_a_red_inline(
      "value.is_a? Array(Array(Int32))", "nested-generic-unparenthesized"
    )
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    outer_array = tree.resolve(predicate.children[1])
    outer_array.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    tree.resolve(outer_array.children[1]).kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
    source.should contain("value.is_a? Array(Array(Int32))")
  end

  it "authenticates recursive combinations of the represented type nodes" do
    [
      {"nullable-generic-argument", "value.is_a?(Array(Item?))"},
      {"generic-under-union", "value.is_a?(Array(Item) | Other)"},
      {"grouped-union-generic-argument", "value.is_a?(Array((Item | Other)))"},
      {"repeated-nullable-suffix", "value.is_a?(Item??)"},
    ].each_with_index do |(label, body), index|
      _source, result = parse_is_a_red_inline(body, "recursive-profile-#{index}-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
      pending = [predicate.children.last]
      visited = Set(Int32).new
      until pending.empty?
        ref = pending.pop
        visited.add?(ref.index.to_i32).should_not be_nil
        node = tree.resolve(ref)
        node.kind.in?(
          AdamasV2::SyntaxNodeKind::Path,
          AdamasV2::SyntaxNodeKind::GenericType,
          AdamasV2::SyntaxNodeKind::GroupedType,
          AdamasV2::SyntaxNodeKind::UnionType,
          AdamasV2::SyntaxNodeKind::NilableType
        ).should be_true
        if node.kind.path?
          node.children.each do |child|
            segment = tree.resolve(child)
            segment.kind.path_segment?.should be_true
            segment.children.should be_empty
          end
        else
          node.children.each { |child| pending << child }
        end
      end
      visited.should_not be_empty
    end
  end

  it "admits represented named generic arguments and trailing commas on both IsA routes" do
    forms = [
      {"parenthesized-trailing-comma", "value.is_a?(Array(Int32,))", "Array(Int32,)", false},
      {"parenthesized-named-argument", "value.is_a?(NamedTuple(foo: Int32))", "NamedTuple(foo: Int32)", true},
      {"parenthesized-named-value-newline", "value.is_a?(NamedTuple(foo:\n  Int32))", "NamedTuple(foo:\n  Int32)", true},
      {"bare-trailing-comma", "value.is_a? Array(Int32,)", "Array(Int32,)", false},
      {"bare-named-argument", "value.is_a? NamedTuple(foo: Int32)", "NamedTuple(foo: Int32)", true},
      {"bare-named-value-newline", "value.is_a? NamedTuple(foo:\n  Int32)", "NamedTuple(foo:\n  Int32)", true},
    ]

    forms.each do |label, body, expected_type, named_argument|
      _source, result = parse_is_a_red_inline(body, "generic-edge-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
      generic = tree.resolve(predicate.children[1])
      generic.kind.should eq(AdamasV2::SyntaxNodeKind::GenericType)
      String.new(tree.revision.bytes[generic.span.start_byte.to_i...generic.span.end_byte.to_i])
        .should eq(expected_type)

      argument = tree.resolve(generic.children[1])
      if named_argument
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedTypeArgument)
        argument.name.should eq("foo")
        argument.children.size.should eq(1)
        value = tree.resolve(argument.children.first)
        value.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        tree.resolve(value.children.first).name.should eq("Int32")
      else
        argument.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
        tree.resolve(argument.children.first).name.should eq("Int32")
      end
    end
  end

  it "admits trivia owned by generic and grouped type delimiters in either IsA route" do
    forms = [
      {"bare-generic-delimiter-trivia", "value.is_a? Array(\n  Int32\n)", "Array(\n  Int32\n)"},
      {"bare-named-delimiter-trivia", "value.is_a? NamedTuple(foo:\n  Int32)", "NamedTuple(foo:\n  Int32)"},
      {"bare-union-after-pipe", "value.is_a? Array(Int32 |\n  String)", "Array(Int32 |\n  String)"},
      {"parenthesized-grouped-union", "value.is_a?((Int32 |\n  String))", "(Int32 |\n  String)"},
    ]

    forms.each do |label, body, expected_type|
      _source, result = parse_is_a_red_inline(body, "delimiter-trivia-#{label}")
      result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
      tree = result.tree.not_nil!
      predicate = tree.nodes.find(&.kind.is_a_predicate?).not_nil!
      type_node = tree.resolve(predicate.children.last)
      String.new(tree.revision.bytes[type_node.span.start_byte.to_i...type_node.span.end_byte.to_i])
        .should eq(expected_type)
    end

    _source, union_result = parse_is_a_red_inline(
      "value.is_a?(Array(Int32 |\n  String))", "delimiter-trivia-parenthesized-union"
    )
    union_result.status.should eq(AdamasV2::ParseStatus::Complete), union_result.issue.try(&.message)
    union_tree = union_result.tree.not_nil!
    union_predicate = union_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    union_generic = union_tree.resolve(union_predicate.children.last)
    union = union_tree.resolve(union_generic.children.last)
    union.kind.should eq(AdamasV2::SyntaxNodeKind::UnionType)
    union.children.size.should eq(2)
  end

  it "keeps a bare IsA target newline as the outer expression boundary" do
    source = "class IsAPredicateRedControl\n  def check(value)\n    value.is_a? Item\n    next_call\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-bare-newline-boundary", "mem://is-a-red/bare-newline-boundary", "root"),
      source.to_slice
    )
    result = AdamasV2::Parser.new(revision).parse
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "check" }.not_nil!
    body = tree.resolve(method.children.last)
    body.kind.should eq(AdamasV2::SyntaxNodeKind::MethodBody)
    body.children.size.should eq(1)
    expressions = tree.resolve(body.children.first)
    expressions.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions)
    expressions.children.size.should eq(2)
    tree.resolve(expressions.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::IsAPredicate)
    next_call = tree.resolve(expressions.children.last)
    next_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    next_call.name.should eq("next_call")
  end

  it "preserves the outer call terminator when a recursive IsA target is malformed" do
    source, result = parse_is_a_red_inline(
      "value.is_a?(Array(Array(Int32))", "missing-is-a-outer-close"
    )
    source.should contain("value.is_a?(Array(Array(Int32))")
    result.status.should eq(AdamasV2::ParseStatus::Rejected)
    result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::ExpectedRightParen)
    result.tree.should be_nil
    result.root.should be_nil
  end

  it "admits only the captured receiver and same-line or multiline type layouts" do
    _source, tree, predicates = expect_complete_is_a_fixture("is_a_receiver_layouts", 6)
    predicates.map { |node| tree.resolve(node.children.first).kind.to_s }.should eq(
      ["Var", "InstanceVariable", "Call", "Call", "Var", "Var"]
    )
    predicates.all? { |node| tree.resolve(node.children.last).kind.to_s == "Path" }.should be_true
  end

  it "admits the captured method-body, return, call, assignment, if, and unless slots" do
    expect_complete_is_a_fixture("is_a_expression_slots", 6)
  end

  it "preserves the measured grouping and distinct nil-check AST shape" do
    source, tree, _predicates = expect_complete_is_a_fixture("is_a_grouping_and_postfix", 4)
    nil_suffix = tree.nodes.find(&.kind.nil_predicate?).not_nil!
    nil_suffix.children.size.should eq(1)
    nil_suffix_start = nil_suffix.span.start_byte.to_i32
    nil_suffix_length = (nil_suffix.span.end_byte - nil_suffix.span.start_byte).to_i32
    source.byte_slice(nil_suffix_start, nil_suffix_length).should end_with(".nil?")
    tree.resolve(nil_suffix.children.first).kind.to_s.should eq("IsAPredicate")
    tree.nodes.any? { |node| node.kind.call? && node.name == "to_s" }.should be_true
  end

  it "admits measured prefix negation and binary conjunction without shorthand" do
    source, _tree, predicates = expect_complete_is_a_fixture("is_a_prefix_binary_shorthand", 2)
    source.should contain("!value.is_a?(Item)")
    source.should contain("value.is_a?(Item) && flag")
    _tree.nodes.any?(&.kind.and?).should be_true
  end

  it "charges each new predicate node to the existing all-or-nothing node budget" do
    source, complete = parse_is_a_red_fixture("is_a_parenthesized_types")
    complete.status.should eq(AdamasV2::ParseStatus::Complete), complete.issue.try(&.message)
    complete_tree = complete.tree.not_nil!
    limited_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-red-budget", "mem://is-a-red/budget", "root"),
      source.to_slice
    )
    limited = AdamasV2::Parser.new(
      limited_revision,
      AdamasV2::ParseBudget.new(max_nodes: complete_tree.nodes.size - 1)
    ).parse
    limited.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)
    limited.tree.should be_nil
  end

  it "admits keyword names and optional-result self methods while refusing pseudo-method declarations" do
    _source, admitted = parse_is_a_red_header("def unless(value : Int32)", "measured-keyword-name")
    admitted.status.should eq(AdamasV2::ParseStatus::Complete), admitted.issue.try(&.message)
    admitted_tree = admitted.tree.not_nil!
    admitted_tree.nodes.count { |node| node.kind.method_def? && node.name == "unless" }.should eq(1)

    union_source, union_result = parse_is_a_red_header("def self.union(value : Int32)", "self-union-optional-result")
    union_result.status.should eq(AdamasV2::ParseStatus::Complete), union_result.issue.try(&.message)
    union_tree = union_result.tree.not_nil!
    union_method = union_tree.nodes.find { |node| node.kind.method_def? && node.name == "union" }.not_nil!
    union_method.children.size.should eq(3)
    union_tree.resolve(union_method.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    union_signature = union_tree.resolve(union_method.children[1])
    union_signature.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSignature)
    union_signature.children.size.should eq(1)
    union_parameter = union_tree.resolve(union_signature.children.first)
    union_parameter.kind.should eq(AdamasV2::SyntaxNodeKind::MethodParameter)
    union_parameter.name.should eq("value")
    union_type = union_tree.resolve(union_parameter.children.first)
    union_type.kind.should eq(AdamasV2::SyntaxNodeKind::Path)
    String.new(union_result.revision.bytes[union_type.span.start_byte.to_i...union_type.span.end_byte.to_i]).should eq("Int32")
    union_source.byte_slice(
      union_method.span.start_byte.to_i32,
      (union_method.span.end_byte - union_method.span.start_byte).to_i32
    ).should contain("def self.union(value : Int32)")

    _pseudo_source, pseudo = parse_is_a_red_header("def is_a?(value : Int32)", "pseudo-method-declaration")
    pseudo.status.should eq(AdamasV2::ParseStatus::Unsupported), pseudo.issue.try(&.message)
    pseudo.tree.should be_nil
    pseudo.root.should be_nil
  end
end

describe "IsA neighboring syntax preservation" do
  it "keeps ordinary calls, nil predicates, simple as?, and responds_to? distinct" do
    _call_source, call_result = parse_is_a_red_inline("value.to_s", "ordinary-call")
    call_result.status.should eq(AdamasV2::ParseStatus::Complete), call_result.issue.try(&.message)
    call_tree = call_result.tree.not_nil!
    call_tree.nodes.any? { |node| node.kind.call? && node.name == "to_s" }.should be_true
    call_tree.nodes.none? { |node| node.kind.to_s == "IsAPredicate" }.should be_true

    _nil_source, nil_result = parse_is_a_red_inline("value.nil?", "nil-predicate")
    nil_result.status.should eq(AdamasV2::ParseStatus::Complete), nil_result.issue.try(&.message)
    nil_tree = nil_result.tree.not_nil!
    nil_tree.nodes.any?(&.kind.nil_predicate?).should be_true
    nil_tree.nodes.none? { |node| node.kind.to_s == "IsAPredicate" }.should be_true

    _cast_source, cast_result = parse_is_a_red_inline("value.as?(Int32)", "simple-as-question")
    cast_result.status.should eq(AdamasV2::ParseStatus::Complete), cast_result.issue.try(&.message)
    cast_result.tree.not_nil!.nodes.any?(&.kind.nilable_cast?).should be_true

    _responds_source, responds_result = parse_is_a_red_inline("value.responds_to?(:to_s)", "responds-to")
    responds_result.status.should eq(AdamasV2::ParseStatus::Complete), responds_result.issue.try(&.message)
    responds_tree = responds_result.tree.not_nil!
    responds_tree.nodes.any?(&.kind.responds_to_predicate?).should be_true
    responds_tree.nodes.none?(&.kind.is_a_predicate?).should be_true
  end

  it "admits IsA in the existing receiver-shorthand owner without widening type targets" do
    _cast_source, generic_cast = parse_is_a_red_inline("value.as?(Array(Int32))", "generic-as-question")
    generic_cast.status.should eq(AdamasV2::ParseStatus::Unsupported)
    generic_cast.tree.should be_nil

    shorthand_source = "class IsAPredicateShorthandGuard\n  def check\n    @values.select(&.is_a?(String)).size\n  end\nend\n"
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("is-a-red-shorthand", "mem://is-a-red/shorthand", "root"),
      shorthand_source.to_slice
    )
    shorthand = AdamasV2::Parser.new(revision).parse
    shorthand.status.should eq(AdamasV2::ParseStatus::Complete), shorthand.issue.try(&.message)
    shorthand_tree = shorthand.tree.not_nil!
    predicate = shorthand_tree.nodes.find(&.kind.is_a_predicate?).not_nil!
    shorthand_tree.resolve(predicate.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::ImplicitBlockReceiver)
  end
end
