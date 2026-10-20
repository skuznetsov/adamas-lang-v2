require "../spec_helper"
require "digest/sha256"
require "set"

private IF_FRONTIER_FIXTURE_ROOT      = File.join(__DIR__, "fixtures", "common_if")
private IF_FRONTIER_POSITIVE_FIXTURES = [
  {"01-method-if-else.cr", "eea41878af1a263d544743c91414b102318661841e08222f87ec6f1425c6fcfd", "if"},
  {"02-method-assignment-if-else.cr", "845f75d254d8ca507b9b2b4444c7df960a3c3115fdabb1fd2ef201d16a2b0119", "if"},
  {"03-method-assignment-if-no-else.cr", "2cb19d11193ef885ac674b58424efc4567372c2183c61ea5694232cc5faf27d9", "if"},
  {"04-method-assignment-if-elsif.cr", "98cb7d950ef829c8ff665a74f35269bb8bc01c1933fb230e2009778018d0f40c", "if"},
  {"05-method-assignment-if-arm-assignment.cr", "d5f06e2463ab1fac29e629673072ea1d9dbcd2842efa20d0205a7a7abb41ed07", "if"},
  {"06-top-level-call-argument-if.cr", "74ab1cc54145e92d502e25b7126213c8b807673d2256de349c8f792a629cda9d", "if"},
  {"07-top-level-parenthesized-if.cr", "4f660e2ddf31ab63436662d7d0612a95053086f6a341a5fee139e61f8083664b", "if"},
  {"08-top-level-case-subject-if.cr", "3d19b916ec34cf61f390979df5e923882214413d3eaa2e7bec42329631b356ed", "if"},
  {"09-top-level-call-argument-if-plus.cr", "4fe87f4d0a52c5a942ad91d0eaa32706605b01fabae57f911896a9aef273a07c", "if"},
  {"10-method-assignment-unless-else.cr", "f1bbd6e50b945d43f715a89d519624791efc1ec8ba9f24312b803bbb582275b9", "unless"},
  {"11-method-postfix-if.cr", "2ea7503a0be3beed60bdd31edf47540f9e4edc370f7734cf8ec16c5617a80c36", "postfix-if"},
  {"12-method-postfix-unless.cr", "c7ae903b60be6e17c52d920826a435ad3be534769ff9d75cc5b98732fd2d249f", "postfix-unless"},
  {"13-method-loop-transfer-under-if.cr", "aa5e3f5ecfb8faf29ca4eb245406b03c98c72897162bcfd893d33b16e3c09edf", "loop-transfer"},
  {"14-pin-only-empty-then.cr", "7ba6d63bf2affb4a9238a195c9be7dd4f758813767e8c64681312b5c4f8e33c5", "if"},
  {"15-pin-only-empty-else.cr", "7110daf1cf72bc9ce2c807e37673e315ef9fa17eb2db6866fad1ea67aaeaeffe", "if"},
  {"19-method-if-no-else.cr", "3601bf767555cecf2bdf8bc516f345ba756653719081c8114a14873b22e7d670", "if"},
  {"20-method-unless-else.cr", "69d8693a3376beb60f94a4b72c9d2d0c7348acd00e6749c5d3f9920b4ce2fdaf", "unless"},
  {"21-method-if-elsif.cr", "2635cd1c4ecfae791d353807db5627b7bbdd570fdd60b4fa370236451f7d1c23", "if"},
  {"22-method-assignment-nested-if-value.cr", "c832fb296ed7a2b354ae7c830198fd4a11cb0b797c55e90f9b4521fbe4296723", "if"},
  {"23-top-level-call-argument-unless-no-else.cr", "19188ecd32442689f95c81e8f6cce8b264a060248c39e7557f6e4b09aaacde7f", "unless"},
  {"24-top-level-leading-if-plus.cr", "ab911ed4429b05cc74f77af832f5083818c599468ab20f8f327307ac670bb901", "leading-if-plus"},
  {"25-top-level-leading-unless-plus.cr", "a78e20ba24a0091ba46c5a99800ea85be59daf2eb7339f00cb35888865a437b3", "leading-unless-plus"},
]
private IF_FRONTIER_INVALID_FIXTURES = [
  {"16-pin-only-missing-end.cr", "2195ac2898deef1145f74a759283894b978feebca7fba18d47e4cd555758cf03"},
  {"17-pin-only-orphan-else.cr", "3d72907e47f9508df5d2705134236e7999860236e23369e78c7c8544e26c32e6"},
  {"18-pin-only-duplicate-else.cr", "3b0a0577c73e3fe014b1ecaf92924b74591788f707fee31f1d9f75ea2a93ff6d"},
]

private def if_frontier_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("common-if-frontier", "mem://common-if-frontier/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def if_frontier_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def if_frontier_descendant?(tree : AdamasV2::SyntaxTree, root : AdamasV2::SyntaxNode, needle : AdamasV2::SyntaxNode) : Bool
  pending = root.children.dup
  visited = Set(AdamasV2::NodeRef).new
  until pending.empty?
    ref = pending.pop
    next unless visited.add?(ref)
    return true if ref == needle.ref
    pending.concat(tree.resolve(ref).children)
  end
  false
end

private def if_frontier_assert_if_sources(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
  node : AdamasV2::SyntaxNode,
  condition_source : String,
  then_source : String,
  else_source : String,
  label : String,
) : Nil
  node.children.size.should eq(3), label
  children = node.children.map { |ref| tree.resolve(ref) }
  if_frontier_text(revision, children[0].span).should eq(condition_source), label
  if_frontier_text(revision, children[1].span).should eq(then_source), label
  if_frontier_text(revision, children[2].span).should eq(else_source), label
end

describe "common If/Unless grammar Pin25 candidate v4" do
  IF_FRONTIER_POSITIVE_FIXTURES.each do |filename, expected_sha, shape|
    it "accepts or preserves the Pin-measured conditional form #{filename}" do
      source = File.read(File.join(IF_FRONTIER_FIXTURE_ROOT, filename))
      Digest::SHA256.hexdigest(source).should eq(expected_sha), filename
      revision, result = if_frontier_parse(source, filename)
      issue = result.issue.try { |item| "#{item.code}: #{item.message}" } || "none"
      result.status.should eq(AdamasV2::ParseStatus::Complete), issue
      result.issue.should be_nil
      tree = result.tree.not_nil!
      result.root.should eq(tree.root)

      case shape
      when "if", "unless"
        start = source.index(shape).not_nil!.to_i64
        kind = shape == "if" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
        control = tree.nodes.find { |node| node.kind == kind && node.span.start_byte == start }.not_nil!
        ending = control.end_span.not_nil!
        if_frontier_text(revision, ending).should eq("end"), filename
        control.span.end_byte.should eq(ending.end_byte), filename
        control.span.start_byte.should eq(start), filename
        if_frontier_text(revision, control.span).starts_with?(shape).should be_true, filename
        children = control.children.map { |ref| tree.resolve(ref) }
        children.size.should eq(3), filename
        children[0].span.end_byte.should be <= children[1].span.start_byte, filename
        children[1].span.end_byte.should be <= children[2].span.start_byte, filename

        if filename.in?(
             "02-method-assignment-if-else.cr",
             "03-method-assignment-if-no-else.cr",
             "04-method-assignment-if-elsif.cr",
             "05-method-assignment-if-arm-assignment.cr",
             "10-method-assignment-unless-else.cr",
             "22-method-assignment-nested-if-value.cr",
           )
          outer_assignment = tree.nodes.find do |node|
            node.kind == AdamasV2::SyntaxNodeKind::Assign &&
              node.span.start_byte < control.span.start_byte && node.span.end_byte == control.span.end_byte
          end.not_nil!
          outer_assignment.children.last.should eq(control.ref), filename
        end

        if filename.in?("04-method-assignment-if-elsif.cr", "21-method-if-elsif.cr")
          chain = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::If && node.end_span == ending }
          chain.size.should eq(2), filename
          nested = chain.find { |node| node.ref != control.ref }.not_nil!
          control.children[2].should eq(nested.ref), filename
          if_frontier_assert_if_sources(tree, revision, control, "first", "1", if_frontier_text(revision, nested.span), filename)
          if_frontier_assert_if_sources(tree, revision, nested, "second", "2", "3", filename)
          chain.each { |member| member.span.end_byte.should eq(ending.end_byte), filename }
        elsif filename == "22-method-assignment-nested-if-value.cr"
          nested_controls = tree.nodes.select do |node|
            node.kind == AdamasV2::SyntaxNodeKind::If && node.span.start_byte >= control.span.start_byte &&
              node.span.end_byte <= control.span.end_byte
          end
          nested_controls.size.should eq(2), filename
          inner_start = source.index("if", source.index("if").not_nil! + 2).not_nil!.to_i64
          inner = nested_controls.find { |node| node.span.start_byte == inner_start }.not_nil!
          control.children[1].should eq(inner.ref), filename
          if_frontier_assert_if_sources(tree, revision, control, "first", if_frontier_text(revision, inner.span), "3", filename)
          if_frontier_assert_if_sources(tree, revision, inner, "second", "1", "2", filename)
          nested_controls.each do |member|
            end_span = member.end_span.not_nil!
            if_frontier_text(revision, end_span).should eq("end"), filename
            member.span.end_byte.should eq(end_span.end_byte), filename
          end
        elsif filename == "05-method-assignment-if-arm-assignment.cr"
          then_arm = tree.resolve(control.children[1])
          then_arm.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions), filename
          then_arm.children.size.should eq(2), filename
          assignment = tree.resolve(then_arm.children[0])
          assignment.kind.should eq(AdamasV2::SyntaxNodeKind::Assign), filename
          assignment.children.size.should eq(2), filename
          target = tree.resolve(assignment.children[0])
          value = tree.resolve(assignment.children[1])
          target.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
          target.name.should eq("temporary"), filename
          if_frontier_text(revision, target.span).should eq("temporary"), filename
          value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
          if_frontier_text(revision, value.span).should eq("1"), filename
          if_frontier_text(revision, assignment.span).should eq("temporary = 1"), filename
          reference = tree.resolve(then_arm.children[1])
          reference.kind.should eq(AdamasV2::SyntaxNodeKind::Var), filename
          reference.name.should eq("temporary"), filename
          if_frontier_text(revision, reference.span).should eq("temporary"), filename
          assignment.span.start_byte.should be < reference.span.start_byte, filename
        elsif filename == "06-top-level-call-argument-if.cr" || filename == "23-top-level-call-argument-unless-no-else.cr"
          call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
          call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect), filename
          call.children.size.should eq(1), filename
          call.children.first.should eq(control.ref), filename
        elsif filename == "07-top-level-parenthesized-if.cr"
          call = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
          call.children.size.should eq(1), filename
          paren = tree.resolve(call.children.first)
          paren.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen), filename
          paren.children.size.should eq(1), filename
          paren.children.first.should eq(control.ref), filename
        elsif filename == "08-top-level-case-subject-if.cr"
          case_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.not_nil!
          case_node.children.first.should eq(control.ref), filename
        elsif filename == "09-top-level-call-argument-if-plus.cr"
          consume = tree.nodes.find { |node| node.kind.call? && node.name == "consume" }.not_nil!
          consume.children.size.should eq(1), filename
          plus = tree.resolve(consume.children.first)
          plus.kind.should eq(AdamasV2::SyntaxNodeKind::Call), filename
          plus.name.should eq("+"), filename
          plus.call_form.should eq(AdamasV2::CallForm::Operator), filename
          plus.children.size.should eq(2), filename
          plus.children.first.should eq(control.ref), filename
          right = tree.resolve(plus.children.last)
          right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
          if_frontier_text(revision, right.span).should eq("1"), filename
          plus.span.start_byte.should eq(control.span.start_byte), filename
          plus.span.end_byte.should eq(source.rindex(")").not_nil!.to_i64), filename
          if_frontier_text(revision, plus.span).ends_with?("end + 1").should be_true, filename
        end

        if filename.in?("03-method-assignment-if-no-else.cr", "19-method-if-no-else.cr", "23-top-level-call-argument-unless-no-else.cr")
          children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop), filename
        elsif filename == "14-pin-only-empty-then.cr"
          children[1].kind.should eq(AdamasV2::SyntaxNodeKind::Nop), filename
          children[2].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
          if_frontier_text(revision, children[2].span).should eq("1"), filename
        elsif filename == "15-pin-only-empty-else.cr"
          children[1].kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
          if_frontier_text(revision, children[1].span).should eq("1"), filename
          children[2].kind.should eq(AdamasV2::SyntaxNodeKind::Nop), filename
        end
      when "leading-if-plus", "leading-unless-plus"
        keyword = shape == "leading-if-plus" ? "if" : "unless"
        kind = keyword == "if" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
        control = tree.nodes.find { |node| node.kind == kind && node.span.start_byte == 0 }.not_nil!
        ending = control.end_span.not_nil!
        if_frontier_text(revision, ending).should eq("end"), filename
        control.span.end_byte.should eq(ending.end_byte), filename
        plus = tree.nodes.find do |node|
          node.kind.call? && node.call_form == AdamasV2::CallForm::Operator && node.name == "+"
        end.not_nil!
        tree.root.should eq(plus.ref), filename
        plus.children.size.should eq(2), filename
        plus.children.first.should eq(control.ref), filename
        right = tree.resolve(plus.children[1])
        right.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), filename
        if_frontier_text(revision, right.span).should eq("1"), filename
        plus.span.start_byte.should eq(control.span.start_byte), filename
        plus.span.end_byte.should eq(source.rindex("1").not_nil!.to_i64 + 1), filename
        if_frontier_text(revision, plus.span).ends_with?("end + 1").should be_true, filename
      when "postfix-if", "postfix-unless"
        keyword = shape == "postfix-if" ? "if" : "unless"
        kind = keyword == "if" ? AdamasV2::SyntaxNodeKind::If : AdamasV2::SyntaxNodeKind::Unless
        control = tree.nodes.find { |node| node.kind == kind && node.end_span.nil? }.not_nil!
        control.children.size.should eq(3), filename
        control.span.start_byte.should eq(source.index("1").not_nil!.to_i64), filename
        condition = tree.resolve(control.children[0])
        body = tree.resolve(control.children[1])
        body.span.start_byte.should eq(control.span.start_byte), filename
        condition.span.start_byte.should be > body.span.start_byte, filename
        tree.resolve(control.children[2]).kind.should eq(AdamasV2::SyntaxNodeKind::Nop), filename
      when "loop-transfer"
        while_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::While }.not_nil!
        break_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Break }.not_nil!
        next_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Next }.not_nil!
        while_node.children.size.should eq(2), filename
        while_body = tree.resolve(while_node.children[1])
        while_body.kind.should eq(AdamasV2::SyntaxNodeKind::If), filename
        while_body.children.size.should eq(3), filename
        condition = tree.resolve(while_body.children[0])
        if_frontier_text(revision, condition.span).should eq("flag"), filename
        while_body.children[1].should eq(break_node.ref), filename
        while_body.children[2].should eq(next_node.ref), filename
      else
        raise "unknown If frontier shape #{shape}"
      end
    end
  end

  IF_FRONTIER_INVALID_FIXTURES.each do |filename, expected_sha|
    it "keeps malformed If boundary #{filename} tree-free" do
      source = File.read(File.join(IF_FRONTIER_FIXTURE_ROOT, filename))
      Digest::SHA256.hexdigest(source).should eq(expected_sha), filename
      _revision, result = if_frontier_parse(source, filename)
      result.status.should_not eq(AdamasV2::ParseStatus::Complete), filename
      result.issue.should_not be_nil, filename
      result.tree.should be_nil, filename
      result.root.should be_nil, filename
    end
  end
end
