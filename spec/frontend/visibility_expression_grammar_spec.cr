require "../spec_helper"

private def visibility_expression_grammar_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-expression-grammar", "mem://visibility-expression-grammar", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def visibility_expression_grammar_complete(source : String) : AdamasV2::ParseResult
  result = visibility_expression_grammar_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  result
end

private def visibility_expression_grammar_text(result : AdamasV2::ParseResult, span : AdamasV2::SourceSpan) : String
  String.new(result.revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def visibility_expression_grammar_wrapped_call(
  tree : AdamasV2::SyntaxTree,
  name : String,
) : {AdamasV2::SyntaxNode, AdamasV2::SyntaxNode}
  wrapper = tree.nodes.find do |node|
    next false unless node.kind.visibility_modifier? && node.children.size == 1

    child = tree.resolve(node.children.first)
    child.kind.call? && child.name == name
  end.not_nil!
  {wrapper, tree.resolve(wrapper.children.first)}
end

private def visibility_expression_grammar_project_inventory(
  source : String,
  label : String,
) : Tuple(AdamasV2::ParseResult, AdamasV2::ProjectHirSourceSnapshot, AdamasV2::ProjectDeclarationInventory)
  unit = AdamasV2::SourceUnitKey.new(
    "visibility-expression-inventory-#{label}",
    "/visibility-expression-inventory/#{label}.cr",
    "visibility-expression-inventory-#{label}-root",
  )
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  parsed = AdamasV2::Parser.new(revision).parse
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

  captured = AdamasV2::CapturedUnit.new(unit.uri, revision, 0_u64)
  local_requires = [] of AdamasV2::LocalRequireEdge
  closure_status = AdamasV2::SourceClosureStatus::CapturedForLocalProfile
  capture_status = AdamasV2::SourceCaptureStatus::Stable
  sources = AdamasV2::ProjectSourceSnapshot.new(
    unit,
    {unit => captured},
    local_requires,
    closure_status,
    capture_status,
  )
  diagnostics = [] of AdamasV2::CompileDiagnostic
  readiness = AdamasV2::CompileReadiness::ReadyForSemanticPhase
  parsed_sources = AdamasV2::ParsedSourceSnapshot.new(
    sources,
    {unit => parsed},
    diagnostics,
    readiness,
  )
  snapshot_result = AdamasV2::ProjectHirSourceSnapshot.capture(
    parsed_sources,
    AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1,
      max_nodes: 4_000_i64,
      max_require_edges: 1_i64,
      max_events: 4_000_i64,
      max_unit_depth: 1,
      max_ast_depth: 128,
      max_total_source_bytes: 16_384_i64,
    ),
  )
  snapshot_result.should be_a(AdamasV2::ProjectHirSourceSnapshot), label
  snapshot = snapshot_result.as(AdamasV2::ProjectHirSourceSnapshot)
  {parsed, snapshot, AdamasV2::ProjectDeclarationInventory.from_snapshot(snapshot)}
end

private def visibility_expression_grammar_string_interior_tree : AdamasV2::SyntaxTree
  source = "\"private 1\"\n"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("visibility-expression-forged-string", "mem://visibility-expression-forged-string", "root"),
    source.to_slice,
  )
  keyword_start = source.index("private").not_nil!.to_i64
  digit_start = source.index("1").not_nil!.to_i64
  arena = AdamasV2::ArenaId.create(revision, "visibility-expression-forged-string")
  number_ref = AdamasV2::NodeRef.new(arena, 0_i64)
  wrapper_ref = AdamasV2::NodeRef.new(arena, 1_i64)
  number_span = AdamasV2::SourceSpan.new(revision, digit_start, digit_start + 1)
  wrapper_span = AdamasV2::SourceSpan.new(revision, keyword_start, digit_start + 1)
  number = AdamasV2::SyntaxNode.new(
    number_ref,
    AdamasV2::SyntaxNodeKind::NumberLiteral,
    number_span,
    nil,
    "1",
    [] of AdamasV2::NodeRef,
    integer_literal: AdamasV2::IntegerLiteralPayload.new("1", 1_i64, AdamasV2::IntegerLiteralKind::Decimal),
  )
  wrapper = AdamasV2::SyntaxNode.new(
    wrapper_ref,
    AdamasV2::SyntaxNodeKind::VisibilityModifier,
    wrapper_span,
    nil,
    nil,
    [number_ref],
    visibility: AdamasV2::DeclarationVisibility::Private,
  )
  AdamasV2::SyntaxTree.new(revision, arena, wrapper_ref, [number, wrapper])
end

describe "visibility expression grammar" do
  it "parses the nominal getter expression from the initial public-parser regression" do
    result = visibility_expression_grammar_complete("class Probe\n  private getter io\nend\n")
    tree = result.tree.not_nil!
    wrapper, getter = visibility_expression_grammar_wrapped_call(tree, "getter")

    wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    visibility_expression_grammar_text(result, wrapper.span).should eq("private getter io")
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    tree.resolve(getter.children.first).name.should eq("io")
  end

  it "keeps typed getter, property, setter, accessor, and method declaration shapes distinct" do
    source = <<-CR
      class Probe
        protected getter count : Int32
        private property name
        protected setter state
        private accessor ready
        private def build
          1
        end
      end
      CR
    result = visibility_expression_grammar_complete(source)
    tree = result.tree.not_nil!

    getter_wrapper, getter = visibility_expression_grammar_wrapped_call(tree, "getter")
    getter_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    getter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)
    getter.children.size.should eq(1)
    declaration = tree.resolve(getter.children.first)
    declaration.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
    tree.resolve(declaration.children.first).name.should eq("count")
    tree.resolve(declaration.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::Path)

    property_wrapper, property = visibility_expression_grammar_wrapped_call(tree, "property")
    property_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    property.call_form.should eq(AdamasV2::CallForm::NominalProperty)

    setter_wrapper, setter = visibility_expression_grammar_wrapped_call(tree, "setter")
    setter_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Protected)
    setter.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)

    accessor_wrapper, accessor = visibility_expression_grammar_wrapped_call(tree, "accessor")
    accessor_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    accessor.call_form.should eq(AdamasV2::CallForm::ImplicitArguments)

    method_wrapper = tree.nodes.find do |node|
      node.kind.visibility_modifier? && node.children.size == 1 &&
        tree.resolve(node.children.first).kind.method_def?
    end.not_nil!
    tree.resolve(method_wrapper.children.first).name.should eq("build")

    unwrapped_result = visibility_expression_grammar_complete("class LegacyGetter\n  getter count : Int32\nend\n")
    unwrapped_tree = unwrapped_result.tree.not_nil!
    unwrapped_getter = unwrapped_tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    unwrapped_type = unwrapped_tree.resolve(unwrapped_getter.children.first)
    unwrapped_type.kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)

    root_getter_result = visibility_expression_grammar_complete("private getter count : Int32\n")
    root_getter_tree = root_getter_result.tree.not_nil!
    root_getter_wrapper, root_getter = visibility_expression_grammar_wrapped_call(root_getter_tree, "getter")
    root_getter_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    root_getter_tree.resolve(root_getter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)

    method_getter_result = visibility_expression_grammar_complete(
      "def run\n  private getter count : Int32\nend\n",
    )
    method_getter_tree = method_getter_result.tree.not_nil!
    method_getter_wrapper, method_getter = visibility_expression_grammar_wrapped_call(method_getter_tree, "getter")
    method_getter_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    method_getter_tree.resolve(method_getter.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::TypeDeclaration)
  end

  it "parses visibility as a root expression around calls and literals" do
    [
      {"private refresh\n", AdamasV2::DeclarationVisibility::Private, "refresh"},
      {"protected self.configure(1)\n", AdamasV2::DeclarationVisibility::Protected, "configure"},
    ].each do |entry|
      source = entry[0]
      expected_visibility = entry[1]
      expected_name = entry[2]
      result = visibility_expression_grammar_complete(source)
      tree = result.tree.not_nil!
      wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
      wrapper.visibility.should eq(expected_visibility)
      child = tree.resolve(wrapper.children.first)
      child.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
      child.name.should eq(expected_name)
      if expected_name == "refresh"
        child.call_form.should eq(AdamasV2::CallForm::Implicit)
      else
        child.call_form.should eq(AdamasV2::CallForm::ReceiverParenthesized)
        child.children.size.should eq(2)
        tree.resolve(child.children.last).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
      end
    end

    literal_result = visibility_expression_grammar_complete("protected 1\n")
    literal_tree = literal_result.tree.not_nil!
    literal_wrapper = literal_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    literal_tree.resolve(literal_wrapper.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    named_result = visibility_expression_grammar_complete("class Probe\n  private configure(1, enabled: true)\nend\n")
    named_tree = named_result.tree.not_nil!
    named_wrapper, configure = visibility_expression_grammar_wrapped_call(named_tree, "configure")
    named_wrapper.visibility.should eq(AdamasV2::DeclarationVisibility::Private)
    configure.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    configure.children.size.should eq(2)
    named_tree.resolve(configure.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    named_argument = named_tree.resolve(configure.children.last)
    named_argument.kind.should eq(AdamasV2::SyntaxNodeKind::NamedArgument)
    named_argument.name.should eq("enabled")
  end

  it "retains assignment, local-binding, and postfix-if child roles" do
    root_source = "private x = 1\nx\n"
    root_result = visibility_expression_grammar_complete(root_source)
    root_tree = root_result.tree.not_nil!
    root_wrapper = root_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    assignment = root_tree.resolve(root_wrapper.children.first)
    assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign)
    root_tree.resolve(assignment.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    later_x = root_tree.nodes.find do |node|
      node.kind.var? && node.name == "x" && node.span.start_byte > assignment.span.end_byte
    end.not_nil!
    later_x.name.should eq("x")

    compound_source = "x = 1\nprivate x += 1\nx\n"
    compound_result = visibility_expression_grammar_complete(compound_source)
    compound_tree = compound_result.tree.not_nil!
    compound_wrapper = compound_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    compound = compound_tree.resolve(compound_wrapper.children.first)
    compound.kind.should eq(AdamasV2::SyntaxNodeKind::OpAssign)
    compound_tree.resolve(compound.children.first).kind.should eq(AdamasV2::SyntaxNodeKind::Var)
    compound_tree.nodes.any? do |node|
      node.kind.var? && node.name == "x" && node.span.start_byte > compound.span.end_byte
    end.should be_true

    postfix_source = <<-CR
      class Probe
        def run
          enabled = true
          private decorate(io) if enabled
        end
      end
      CR
    postfix_result = visibility_expression_grammar_complete(postfix_source)
    postfix_tree = postfix_result.tree.not_nil!
    wrapper = postfix_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    postfix_if = postfix_tree.nodes.find do |node|
      node.kind.if? && node.children.any? { |ref| postfix_tree.resolve(ref).ref == wrapper.ref }
    end.not_nil!
    postfix_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    postfix_tree.resolve(wrapper.children.first).name.should eq("decorate")

    nominal_postfix_result = visibility_expression_grammar_complete(
      "class Probe\n  private decorate(io) if enabled\nend\n",
    )
    nominal_postfix_tree = nominal_postfix_result.tree.not_nil!
    nominal_wrapper, nominal_call = visibility_expression_grammar_wrapped_call(nominal_postfix_tree, "decorate")
    nominal_if = nominal_postfix_tree.nodes.find do |node|
      node.kind.if? && node.children.any? { |ref| nominal_postfix_tree.resolve(ref).ref == nominal_wrapper.ref }
    end.not_nil!
    nominal_if.kind.should eq(AdamasV2::SyntaxNodeKind::If)
    nominal_call.children.size.should eq(1)
    nominal_postfix_tree.resolve(nominal_call.children.first).name.should eq("io")
  end

  it "keeps nominal getter expansion opaque to declaration inventory and native lowering" do
    control_source = "class Probe\n  def existing\n    1\n  end\nend\n"
    control_result, control_snapshot, control_inventory = visibility_expression_grammar_project_inventory(control_source, "control")
    control_inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Complete)
    control_inventory.unknowns.should be_empty
    control_inventory.events.any? { |event| event.name == "existing" }.should be_true
    control_tree = control_result.tree.not_nil!
    control_literal = control_tree.nodes.find(&.kind.number_literal?).not_nil!
    control_lowering = AdamasV2::ScalarLowerer.new(control_result.revision).lower_roots(
      control_tree,
      [control_literal.ref],
      control_literal.span,
    )
    control_lowering.success?.should be_true
    control_snapshot.nominal_index.source_declaration_events.size.should be > 0

    getter_source = "class Probe\n  def existing\n    1\n  end\n  private getter io\nend\n"
    getter_result, getter_snapshot, getter_inventory = visibility_expression_grammar_project_inventory(getter_source, "getter")
    getter_inventory.coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
    getter_inventory.events.any? { |event| event.name == "existing" }.should be_true
    getter_inventory.events.any? { |event| event.name.in?("io", "getter") }.should be_false
    getter_call_site = getter_inventory.call_sites.find { |site| site.name == "getter" }.not_nil!
    getter_call_site.hook_barrier_reason.should eq(AdamasV2::ProjectDeclarationUnknownReason::UnexpandedHook)
    getter_tree = getter_result.tree.not_nil!
    getter_call = getter_tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    getter_call_site.hook_barrier.not_nil!.source_ref.node_ref.should eq(getter_call.ref)
    getter_snapshot.resolve(getter_call_site.hook_barrier.not_nil!).kind.call?.should be_true

    getter_wrapper = getter_tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    native_getter = AdamasV2::ScalarLowerer.new(getter_result.revision).lower_roots(
      getter_tree,
      [getter_wrapper.ref],
      getter_wrapper.span,
    )
    native_getter.success?.should be_false
    native_getter.tree.should be_nil
    native_getter.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
  end

  it "rejects a missing visibility operand and string-interior keyword forgery" do
    malformed = visibility_expression_grammar_parse("private\n")
    malformed.status.should eq(AdamasV2::ParseStatus::Rejected), malformed.issue.try(&.message)
    malformed.tree.should be_nil

    error = expect_raises(ArgumentError) do
      visibility_expression_grammar_string_interior_tree
    end
    error.message.should eq("VisibilityModifier requires one supported declaration and exact private/protected metadata")
  end
end
