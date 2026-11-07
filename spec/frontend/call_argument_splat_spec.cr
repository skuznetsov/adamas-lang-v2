require "../spec_helper"
require "digest/sha256"
require "json"
require "./syntax_tree_mutation_helpers"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"
require "../../tools/candidate/source_closure_candidate_tree/schema_identity"
require "../../tools/candidate/source_closure_candidate_tree/model"
require "../../tools/candidate/source_closure_candidate_tree/member_serializer"

private def call_argument_splat_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("call-argument-splat-spec", "mem://call-argument-splat/#{label}", "root"),
    source.to_slice,
  )
  AdamasV2::Parser.new(revision).parse
end

private def call_argument_splat_complete!(source : String, label : String) : AdamasV2::SyntaxTree
  result = call_argument_splat_parse(source, label)
  detail = result.issue.try { |issue| "#{issue.message} at #{issue.range.inspect}" }
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{detail}"
  result.issue.should be_nil
  result.tree.not_nil!
end

private def call_argument_splat_assert_shape!(
  tree : AdamasV2::SyntaxTree,
  source : String,
  splat : AdamasV2::SyntaxNode,
) : AdamasV2::SyntaxNode
  splat.kind.to_s.should eq("CallArgumentSplat")
  splat.name.should be_nil
  splat.value.should be_nil
  splat.call_form.should be_nil
  splat.name_span.should be_nil
  splat.children.size.should eq(1)
  operand = tree.resolve(splat.children.first)
  splat.span.end_byte.should eq(operand.span.end_byte)
  splat.span.start_byte.should be < operand.span.start_byte
  String.new(source.to_slice[splat.span.start_byte.to_i...splat.span.end_byte.to_i]).should eq(
    "*" + String.new(source.to_slice[operand.span.start_byte.to_i...operand.span.end_byte.to_i])
  )
  operand
end

private def call_argument_splat_copy(
  node : AdamasV2::SyntaxNode,
  kind : AdamasV2::SyntaxNodeKind = node.kind,
  children : Array(AdamasV2::NodeRef) = node.children,
  call_form : AdamasV2::CallForm? = node.call_form,
  name_span : AdamasV2::SourceSpan? = node.name_span,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    node.ref,
    kind,
    node.span,
    node.name,
    node.value,
    children,
    call_form,
    name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span,
    node.multi_assignment_layout,
    node.external_parameter_name,
    node.float_literal,
    regex_options: node.regex_options,
  )
end

private class CallArgumentSplatResolverSpy < AdamasV2::ScalarCallResolver
  getter calls : Array(Tuple(String, Int32, AdamasV2::SourceSpan))

  def initialize
    @calls = [] of Tuple(String, Int32, AdamasV2::SourceSpan)
  end

  def resolve(name : String, argument_count : Int32, span : AdamasV2::SourceSpan) : AdamasV2::ScalarResolvedCall
    @calls << {name, argument_count, span}
    raise AdamasV2::ScalarCallResolutionError.new(AdamasV2::NativeDiagnostic.new(
      AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall,
      "test resolver observed an unknown target",
      span,
    ))
  end
end

private def call_argument_splat_serialize_inline_source(source : String, label : String, schema_id : String)
  schema_path = if schema_id == CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID
                  "tools/candidate/source_closure_candidate_schema_v4.json"
                else
                  "tools/candidate/source_closure_candidate_schema_v5.json"
                end
  manifest_sha256 = "a" * 64
  closure_sha256 = "b" * 64
  member_path = "inline/#{label}.cr"
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new(
      "adamas-v2-source-closure",
      "source-closure://#{manifest_sha256}/#{member_path}",
      "closure:#{closure_sha256}",
    ),
    source.to_slice,
  )
  result = AdamasV2::Parser.new(revision).parse
  result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"

  identity = CandidateSourceClosureTree::CaptureIdentity.new(
    manifest_sha256,
    closure_sha256,
    "c" * 40,
    "1.21.1",
    "d" * 40,
    "e" * 40,
    Digest::SHA256.hexdigest(File.read(schema_path)),
    schema_id,
  )
  member = CandidateSourceClosureTree::Member.new(
    0,
    member_path,
    source.bytesize.to_i32,
    Digest::SHA256.hexdigest(source),
  )
  serialized = CandidateSourceClosureTree::MemberSerializer.new(identity, member, revision).serialize(result)
  {result, serialized}
end

describe "call argument splats" do
  it "preserves repeated splat order and distinguishes receiver commands from spaced multiplication" do
    source = <<-CRYSTAL
      class CallArgumentSplatOrderingProbe
        def run(first, items, more_items, last, receiver, left, right)
          consume(first, *items, *more_items, last, named: true)
          receiver.consume *items
          consume * items
          receiver.combine(left * right)
        end
      end
      CRYSTAL
    tree = call_argument_splat_complete!(source, "ordered-command-and-operator")
    direct = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    direct_children = direct.children.map { |ref| tree.resolve(ref) }
    direct_children.map(&.kind.to_s).should eq(["Var", "CallArgumentSplat", "CallArgumentSplat", "Var", "NamedArgument"])
    direct_children[0].name.should eq("first")
    first_splat = call_argument_splat_assert_shape!(tree, source, direct_children[1])
    first_splat.name.should eq("items")
    second_splat = call_argument_splat_assert_shape!(tree, source, direct_children[2])
    second_splat.name.should eq("more_items")
    direct_children[3].name.should eq("last")
    direct_children[4].name.should eq("named")
    tree.named_call_argument_member?(direct_children[4].ref).should be_true

    receiver_command = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ReceiverCommandArguments
    end.not_nil!
    command_roles = receiver_command.receiver_argument_children.not_nil!
    command_roles[0].should_not be_nil
    command_roles[1].size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(command_roles[1].first)).name.should eq("items")

    operators = tree.nodes.select do |node|
      node.kind.call? && node.name == "*" && node.call_form == AdamasV2::CallForm::Operator
    end
    operators.size.should eq(2)
    operators.each do |operator|
      operator.children.each do |ref|
        tree.resolve(ref).kind.to_s.should_not eq("CallArgumentSplat")
      end
    end
  end

  it "keeps splat markers in command, index, safe-index, and index-write argument roles" do
    source = <<-CRYSTAL
      class CallArgumentSplatHostProbe
        def run(index_or_key, subkeys, items, receiver, value, left, right)
          consume(*items)
          receiver.consume(*items)
          consume *items
          receiver.consume *items
          consume * items
          items[*subkeys]
          receiver[*subkeys]?
          receiver[*subkeys] = value
          self[index_or_key]?.try &.dig?(*subkeys)
          receiver.combine(left * right)
        end
      end
      CRYSTAL
    tree = call_argument_splat_complete!(source, "shared-call-hosts")
    splats = tree.nodes.select { |node| node.kind.to_s == "CallArgumentSplat" }
    splats.size.should eq(8)

    direct = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect
    end.not_nil!
    direct.children.size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(direct.children.first)).name.should eq("items")

    receiver = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    receiver_roles = receiver.receiver_argument_children.not_nil!
    receiver_roles[0].should_not be_nil
    receiver_roles[1].size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(receiver_roles[1].first)).name.should eq("items")

    command = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ImplicitArguments
    end.not_nil!
    command.children.size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(command.children.first)).name.should eq("items")

    index_read = tree.nodes.find do |node|
      node.kind.call? && node.name == "[]" && node.call_form == AdamasV2::CallForm::IndexRead
    end.not_nil!
    read_roles = index_read.receiver_argument_children.not_nil!
    read_roles[1].size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(read_roles[1].first)).name.should eq("subkeys")

    safe_read = tree.nodes.find do |node|
      node.kind.call? && node.name == "[]?" && node.call_form == AdamasV2::CallForm::IndexReadSafe
    end.not_nil!
    safe_roles = safe_read.receiver_argument_children.not_nil!
    safe_roles[1].size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(safe_roles[1].first)).name.should eq("subkeys")

    write = tree.nodes.find do |node|
      node.kind.call? && node.name == "[]=" && node.call_form == AdamasV2::CallForm::IndexWrite
    end.not_nil!
    write_roles = write.receiver_argument_children.not_nil!
    write_roles[1].size.should eq(2)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(write_roles[1].first)).name.should eq("subkeys")
    tree.resolve(write_roles[1].last).name.should eq("value")

    shorthand_target = tree.nodes.find { |node| node.kind.call? && node.name == "dig?" }.not_nil!
    shorthand_roles = shorthand_target.receiver_argument_children.not_nil!
    shorthand_receiver = tree.resolve(shorthand_roles[0].not_nil!)
    shorthand_receiver.kind.implicit_block_receiver?.should be_true
    shorthand_roles[1].size.should eq(1)
    call_argument_splat_assert_shape!(tree, source, tree.resolve(shorthand_roles[1].first)).name.should eq("subkeys")

    operators = tree.nodes.select do |node|
      node.kind.call? && node.name == "*" && node.call_form == AdamasV2::CallForm::Operator
    end
    operators.size.should eq(2)
    operators.first.children.each do |ref|
      tree.resolve(ref).kind.to_s.should_not eq("CallArgumentSplat")
    end
  end

  it "preserves arbitrary assignment operands and their bound-local classification" do
    source = "def run(items)\n  consume(*(rest = items))\n  rest\nend\n"
    tree = call_argument_splat_complete!(source, "assignment-operand")
    call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    call.children.size.should eq(1)
    wrapper = tree.resolve(call.children.first)
    operand = call_argument_splat_assert_shape!(tree, source, wrapper)
    tree.nodes.any? do |node|
      node.kind.assign? && node.span.start_byte >= operand.span.start_byte && node.span.end_byte <= operand.span.end_byte
    end.should be_true
    final_read_start = source.rindex("rest").not_nil!.to_i64
    final_read = tree.nodes.find do |node|
      node.kind.var? && node.span.start_byte == final_read_start && node.span.end_byte == final_read_start + 4
    end.not_nil!
    String.new(source.to_slice[final_read.span.start_byte.to_i...final_read.span.end_byte.to_i]).should eq("rest")
  end

  it "rejects call-tree marker erasure, receiver-role forgery, and bound-local reclassification" do
    source = "def run(items, receiver)\n  receiver.consume(*items)\nend\n"
    tree = call_argument_splat_complete!(source, "ownership-attacks")
    receiver_call = tree.nodes.find do |node|
      node.kind.call? && node.name == "consume" && node.call_form == AdamasV2::CallForm::ReceiverParenthesized
    end.not_nil!
    wrapper = tree.nodes.find { |node| node.kind.to_s == "CallArgumentSplat" }.not_nil!
    operand_ref = wrapper.children.first

    unclaimed_star = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "call-splat-marker-erasure") do |node|
        if node.ref == receiver_call.ref
          call_argument_splat_copy(node, children: [tree.resolve(receiver_call.children.first).ref, operand_ref])
        else
          node
        end
      end
    end
    unclaimed_star.message.not_nil!.should_not be_empty

    displaced_wrapper = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(tree, "call-splat-receiver-forgery") do |node|
        if node.ref == receiver_call.ref
          receiver_ref, _arguments = node.receiver_argument_children.not_nil!
          call_argument_splat_copy(node, children: [wrapper.ref, receiver_ref.not_nil!])
        else
          node
        end
      end
    end
    displaced_wrapper.message.not_nil!.should_not be_empty

    bound_source = "def run(items)\n  consume(*items)\nend\n"
    bound_tree = call_argument_splat_complete!(bound_source, "bound-local-attack")
    bound_local = bound_tree.nodes.find { |node| node.kind.var? && node.name == "items" }.not_nil!
    bound_error = expect_raises(ArgumentError) do
      SyntaxTreeMutationHelpers.rebase_reachable(bound_tree, "call-splat-bound-local-call") do |node|
        if node.ref == bound_local.ref
          call_argument_splat_copy(
            node,
            kind: AdamasV2::SyntaxNodeKind::Call,
            children: [] of AdamasV2::NodeRef,
            call_form: AdamasV2::CallForm::Implicit,
            name_span: node.span,
          )
        else
          node
        end
      end
    end
    bound_error.message.not_nil!.should contain("implicit Call for bound local items must be a Var")
  end

  it "rejects malformed single-splat boundaries and leaves double-splat and annotation hosts unsupported" do
    {
      {"empty operand", "def run\n  consume(*)\nend\n"},
      {"control transfer operand", "def run; consume(*return); end\n"},
      {"space after marker", "def run(items)\n  consume(* items)\nend\n"},
      {"newline after marker", "def run(items)\n  consume(*\n    items)\nend\n"},
      {"comment after marker", "def run(items)\n  consume(*# gap\n    items)\nend\n"},
      {"named argument before splat", "def run(items)\n  consume(named: true, *items)\nend\n"},
    }.each do |label, source|
      result = call_argument_splat_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Rejected), label
      result.tree.should be_nil, label
      result.issue.should_not be_nil, label
    end

    {
      {"double-splat", "def run(kwargs)\n  consume(**kwargs)\nend\n"},
      {"annotation argument", "@[Marker(*items)]\nclass Holder\nend\n"},
    }.each do |label, source|
      result = call_argument_splat_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil, label
      result.issue.should_not be_nil, label
    end
  end

  it "refuses scalar lowering before resolver lookup and preserves ordinary arity resolution" do
    control_source = "def run\n  consume(7)\nend\n"
    control_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("call-argument-splat-native", "mem://call-argument-splat/native-control", "root"),
      control_source.to_slice,
    )
    control_result = AdamasV2::Parser.new(control_revision).parse
    control_result.status.should eq(AdamasV2::ParseStatus::Complete), control_result.issue.try(&.message)
    control_tree = control_result.tree.not_nil!
    control_call = control_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    control_resolver = CallArgumentSplatResolverSpy.new
    control_lowered = AdamasV2::ScalarLowerer.new(control_revision).lower_roots(
      control_tree,
      [control_call.ref],
      control_call.span,
      call_resolver: control_resolver,
    )
    control_lowered.success?.should be_false
    control_lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnresolvedImplicitCall)
    control_resolver.calls.size.should eq(1)
    control_resolver.calls.first[1].should eq(1)

    splat_source = "def run\n  consume(*7)\nend\n"
    splat_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("call-argument-splat-native", "mem://call-argument-splat/native-splat", "root"),
      splat_source.to_slice,
    )
    splat_result = AdamasV2::Parser.new(splat_revision).parse
    splat_result.status.should eq(AdamasV2::ParseStatus::Complete), splat_result.issue.try(&.message)
    splat_tree = splat_result.tree.not_nil!
    splat_call = splat_tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
    splat_resolver = CallArgumentSplatResolverSpy.new
    splat_lowered = AdamasV2::ScalarLowerer.new(splat_revision).lower_roots(
      splat_tree,
      [splat_call.ref],
      splat_call.span,
      call_resolver: splat_resolver,
    )
    splat_lowered.success?.should be_false
    splat_lowered.tree.should be_nil
    splat_lowered.diagnostic.not_nil!.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
    splat_resolver.calls.should be_empty
  end

  it "keeps ordinary calls in V4/V5 while refusing the new splat wrapper" do
    {
      {"v4", CandidateSourceClosureTree::CandidateSchemaIdentity::V4_ID},
      {"v5", CandidateSourceClosureTree::CandidateSchemaIdentity::V5_ID},
    }.each do |profile, schema_id|
      control_result, control_wire = call_argument_splat_serialize_inline_source(
        "def run\n  consume(7)\nend\n",
        "#{profile}-ordinary-call",
        schema_id,
      )
      control_result.status.should eq(AdamasV2::ParseStatus::Complete)
      control_wire.parse_status.should eq("Complete")
      control_wire.projection_status.should eq("Complete"), profile

      splat_result, splat_wire = call_argument_splat_serialize_inline_source(
        "def run\n  consume(*7)\nend\n",
        "#{profile}-splat-call",
        schema_id,
      )
      splat_result.status.should eq(AdamasV2::ParseStatus::Complete)
      splat_wire.parse_status.should eq("Complete")
      splat_wire.projection_status.should eq("Rejected"), profile
      document = JSON.parse(String.new(splat_wire.bytes))
      document["projection"].as_h["status"].as_s.should eq("Rejected"), profile
      document["tree"].as_nil.should be_nil, profile
    end
  end
end
