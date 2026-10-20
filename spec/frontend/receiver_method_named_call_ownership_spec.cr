require "../spec_helper"

private def receiver_method_named_call_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("receiver-method-named-call-spec", "mem://receiver-method-named-call/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def receiver_method_named_call_clone(
  node : AdamasV2::SyntaxNode,
  ref : AdamasV2::NodeRef = node.ref,
  span : AdamasV2::SourceSpan = node.span,
  children : Array(AdamasV2::NodeRef) = node.children,
) : AdamasV2::SyntaxNode
  AdamasV2::SyntaxNode.new(
    ref,
    node.kind,
    span,
    node.name,
    node.value,
    children,
    node.call_form,
    node.name_span,
    node.path_is_absolute,
    node.is_struct,
    node.is_abstract,
    node.visibility,
    node.end_span,
    node.integer_literal,
    node.block_parameters,
    node.header_span
  )
end

private def receiver_method_named_call_reindex(
  tree : AdamasV2::SyntaxTree,
  source_nodes : Array(AdamasV2::SyntaxNode),
  removed : Set(Int32),
  identity : String,
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, identity)
  remapped = {} of Int32 => AdamasV2::NodeRef
  next_index = 0_i64
  source_nodes.each_with_index do |node, old_index|
    next if removed.includes?(old_index.to_i32)
    remapped[old_index.to_i32] = AdamasV2::NodeRef.new(arena, next_index)
    next_index += 1
  end

  nodes = [] of AdamasV2::SyntaxNode
  source_nodes.each_with_index do |node, old_index|
    next if removed.includes?(old_index.to_i32)
    children = node.children.reject { |child| removed.includes?(child.index.to_i32) }
      .map { |child| remapped[child.index.to_i32] }
    nodes << receiver_method_named_call_clone(node, remapped[old_index.to_i32], children: children)
  end
  root = remapped[tree.root.index.to_i32]
  AdamasV2::SyntaxTree.new(tree.revision, arena, root, nodes)
end

private def receiver_method_named_call_decode(tree : AdamasV2::SyntaxTree) : AdamasV2::SyntaxNode
  tree.nodes.find do |node|
    node.kind.call? && node.name == "decode" && node.call_form == AdamasV2::CallForm::ParenthesizedDirect &&
      node.children.any? { |ref| tree.resolve(ref).kind.named_argument? && tree.resolve(ref).name == "key" }
  end.not_nil!
end

private def receiver_method_named_call_assert_member(
  source : String,
  label : String,
) : AdamasV2::SyntaxTree
  parsed = receiver_method_named_call_parse(source, label)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  receiver_method_named_call_decode(tree).should_not be_nil
  named = tree.nodes.find { |node| node.kind.named_argument? && node.name == "key" }.not_nil!
  tree.named_call_argument_member?(named.ref).should be_true
  tree
end

describe "direct-self method named-call ownership" do
  it "admits private and protected receiver-method owners through their source wrappers" do
    private_source = <<-CRYSTAL
      class ReceiverMethodNamedCallPrivateProbe
        private def self.run(value : Int32) : self
          decode(key: value)
        end
      end
      CRYSTAL
    protected_source = <<-CRYSTAL
      class ReceiverMethodNamedCallProtectedProbe
        protected def self.run(value : Int32) : self
          decode(key: value)
        end
      end
      CRYSTAL

    private_tree = receiver_method_named_call_assert_member(private_source, "private-wrapper")
    private_tree.nodes.find(&.kind.visibility_modifier?).not_nil!.visibility
      .should eq(AdamasV2::DeclarationVisibility::Private)
    protected_tree = receiver_method_named_call_assert_member(protected_source, "protected-wrapper")
    protected_tree.nodes.find(&.kind.visibility_modifier?).not_nil!.visibility
      .should eq(AdamasV2::DeclarationVisibility::Protected)
  end

  it "admits a direct-self named call in a struct represented by ClassDef" do
    source = <<-CRYSTAL
      struct ReceiverMethodNamedCallStructProbe
        def self.run(value : Int32) : self
          decode(key: value)
        end
      end
      CRYSTAL
    tree = receiver_method_named_call_assert_member(source, "struct-owner")
    owner = tree.nodes.find(&.kind.class_def?).not_nil!
    owner.is_struct.should be_true
  end

  it "authenticates named keys inside receiver-method callback bodies" do
    source = <<-CRYSTAL
      class ReceiverMethodNamedCallCallbackProbe
        def self.run(callbacks : Int32) : Int32
          callbacks.each do |value|
            decode(key: value)
          end
          1
        end
      end
      CRYSTAL
    parsed = receiver_method_named_call_parse(source, "callback-boundary")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    wrapper = tree.nodes.find do |node|
      node.kind.call_with_block? && node.children.size == 2 &&
        tree.resolve(node.children.first).name == "each"
    end.not_nil!
    callback = tree.resolve(wrapper.children.first)
    callback.call_form.should eq(AdamasV2::CallForm::Receiver)
    callback.name.should eq("each")
    block = tree.resolve(wrapper.children.last)
    block.kind.block?.should be_true
    block.block_parameters.map(&.name).should eq(["value"])
    decode = receiver_method_named_call_decode(tree)
    decode.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    argument = tree.resolve(decode.children.first)
    argument.kind.named_argument?.should be_true
    argument.name.should eq("key")
    value = tree.resolve(argument.children.first)
    value.kind.var?.should be_true
    value.name.should eq("value")
    tree.named_call_argument_member?(argument.ref).should be_true
    String.new(parsed.revision.bytes[decode.span.start_byte.to_i...decode.span.end_byte.to_i])
      .should eq("decode(key: value)")
  end

  it "keeps named calls inside receiver-method Proc literals outside the admitted route" do
    source = <<-CRYSTAL
      class ReceiverMethodNamedCallProcProbe
        def self.run(value : Int32) : self
          ->(item : Int32) { decode(key: item) }
        end
      end
      CRYSTAL
    parsed = receiver_method_named_call_parse(source, "proc-literal-boundary")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported), parsed.issue.try(&.message)
    parsed.tree.should be_nil
    parsed.root.should be_nil
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    span = issue.range.as(AdamasV2::SourceSpan)
    span.validate_for!(parsed.revision)
    proc_source = "->(item : Int32) { decode(key: item) }"
    span.start_byte.should eq(source.index(proc_source).not_nil!.to_i64)
    span.end_byte.should eq(span.start_byte + proc_source.bytesize.to_i64)
    String.new(parsed.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq(proc_source)
  end

  it "rejects a parser-produced tree that drops the authored self receiver" do
    source = <<-CRYSTAL
      class ReceiverMethodNamedCallReceiverSealProbe
        def self.run(value : Int32) : Int32
          decode(key: value)
        end
      end
      CRYSTAL
    parsed = receiver_method_named_call_parse(source, "receiver-seal-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    receiver = tree.resolve(method.children.first)
    receiver.kind.should eq(AdamasV2::SyntaxNodeKind::MethodSelfReceiver)
    changed_method = receiver_method_named_call_clone(method, children: [method.children[1], method.children[2]])
    nodes = tree.nodes.map { |node| node.ref == method.ref ? changed_method : node }
    expect_raises(ArgumentError) do
      receiver_method_named_call_reindex(
        tree,
        nodes,
        Set{receiver.ref.index.to_i32},
        "receiver-seal-omitted-self"
      )
    end
  end

  it "rejects a receiver retagged onto the result SelfType token" do
    source = <<-CRYSTAL
      class ReceiverMethodNamedCallRetaggedSelfProbe
        def self.run(value : Int32) : self
          decode(key: value)
        end
      end
      CRYSTAL
    parsed = receiver_method_named_call_parse(source, "receiver-retag-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "run" }.not_nil!
    receiver = tree.resolve(method.children.first)
    result_self_start = source.index(": self").not_nil! + ": ".bytesize
    changed_receiver = receiver_method_named_call_clone(
      receiver,
      span: AdamasV2::SourceSpan.new(tree.revision, result_self_start.to_i64, (result_self_start + "self".bytesize).to_i64)
    )
    nodes = tree.nodes.map { |node| node.ref == receiver.ref ? changed_receiver : node }

    expect_raises(ArgumentError) do
      receiver_method_named_call_reindex(tree, nodes, Set(Int32).new, "receiver-seal-retagged-self")
    end
  end

  it "rejects a parser-produced tree that removes its authored visibility wrapper" do
    source = <<-CRYSTAL
      class ReceiverMethodNamedCallVisibilitySealProbe
        private def self.run(value : Int32) : Int32
          decode(key: value)
        end
      end
      CRYSTAL
    parsed = receiver_method_named_call_parse(source, "visibility-seal-source")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    wrapper = tree.nodes.find(&.kind.visibility_modifier?).not_nil!
    method = tree.resolve(wrapper.children.first)
    nominal_body = tree.nodes.find do |node|
      node.kind.nominal_body? && node.children.includes?(wrapper.ref)
    end.not_nil!

    # Keep the original source and every descendant, but replace the wrapper's
    # direct NominalBody edge with its MethodDef child and rebuild a complete
    # arena. A missing visibility seal must not authorize the source method.
    changed_body = receiver_method_named_call_clone(nominal_body, children: [method.ref])
    nodes = tree.nodes.map { |node| node.ref == nominal_body.ref ? changed_body : node }
    expect_raises(ArgumentError) do
      receiver_method_named_call_reindex(
        tree,
        nodes,
        Set{wrapper.ref.index.to_i32},
        "visibility-seal-omitted-wrapper"
      )
    end
  end
end
