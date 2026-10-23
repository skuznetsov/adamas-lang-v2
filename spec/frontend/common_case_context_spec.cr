require "../spec_helper"
require "digest/sha256"

# Source fixture bytes are copied from the bounded Pin/control packets. Their
# hashes are checked below. Expected statuses are this repository's contract;
# no external receipt, matrix JSON, or audit file is loaded at test time.
private alias CaseControlFixture = NamedTuple(
  id: String,
  file: String,
  context: String,
  bytes: Int32,
  sha256: String,
  candidate_expectation: String,
  expected_case_nodes: Int32,
  control_kind: String,
  control_token: String,
)

private CASE_CONTROL_PACKET_ROOT  = File.join(__DIR__, "fixtures", "common_case", "control")
private CASE_COMPOSITION_ROOT     = File.join(__DIR__, "fixtures", "common_case", "composition")
private CASE_PRIMARY_FIXTURE_ROOT = File.join(__DIR__, "fixtures", "common_case", "primary")
# Break/Next rows below check syntax publication only, not runtime destinations.
private CASE_CONTROL_FIXTURES = [
  {id: "00-baseline-nominal-method", file: "00-baseline-nominal-method.cr", context: "existing measured positive baseline", bytes: 103, sha256: "fee0be218bc877ff07f7c75b58901be5e7f9357715ffc30c3aeace121e7e6d6c", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "00-baseline-assignment-rhs", file: "00-baseline-assignment-rhs.cr", context: "existing measured positive baseline", bytes: 40, sha256: "bfee8ec656a145c967a6d619e221d0bf45b68145961fff3e453eb35639f43e64", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "return-method", file: "return-method.cr", context: "method", bytes: 137, sha256: "0447eac6aae23ee202fd57359b1520c8d4a5ad30761b54be96d9cea9dd65a8ca", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Return", control_token: "return"},
  {id: "return-top-level", file: "return-top-level.cr", context: "top_level", bytes: 58, sha256: "aacf22a9a3d1abbc182ce801022ad967cb2b28d564ce2f4531616dc1b2f966d2", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Return", control_token: "return"},
  {id: "return-free-function", file: "return-free-function.cr", context: "free_function", bytes: 100, sha256: "cbf61c92167c3dc545dde14fec0ea0b9492531a5cfe451705a6115dba51662a2", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Return", control_token: "return"},
  {id: "return-callback", file: "return-callback.cr", context: "callback", bytes: 84, sha256: "d0faa0e26b9a25789ceaa22acbd6f618ad7411fbeeab249d52f94f644958384c", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Return", control_token: "return"},
  {id: "return-enclosing-loop", file: "return-enclosing-loop.cr", context: "enclosing_loop", bytes: 194, sha256: "cd73935b42981af7377ff9c5bd06d530e2260d38862104b6fbc895e6ea76645c", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Return", control_token: "return"},
  {id: "if-method", file: "if-method.cr", context: "method", bytes: 185, sha256: "1cd79df6f34712291e73087afadea3c52d4b300c8a0ca6f1d1e36b7714c19afa", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "If", control_token: "if"},
  {id: "if-top-level", file: "if-top-level.cr", context: "top_level", bytes: 90, sha256: "3052a6d0c1a3d8f1b24bd915270391444c78786f228dd48e8b151c67ac838e24", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "If", control_token: "if"},
  {id: "if-free-function", file: "if-free-function.cr", context: "free_function", bytes: 140, sha256: "0c298ac3242030a081c5fecda1a1c42e23733fe28dfa099b70903601e2252ddd", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "If", control_token: "if"},
  {id: "if-callback", file: "if-callback.cr", context: "callback", bytes: 124, sha256: "aed59955488ae9d238024bdb02d3dbd7e2de1489fdb816412d2ef74d57f7f45b", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "If", control_token: "if"},
  {id: "if-enclosing-loop", file: "if-enclosing-loop.cr", context: "enclosing_loop", bytes: 250, sha256: "2a222a1f5b3a430b0ff5005159ac4a0d1d72b48be6139ccae61f6c2ad763d39d", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "If", control_token: "if"},
  {id: "unless-method", file: "unless-method.cr", context: "method", bytes: 189, sha256: "020b254de005ec32dd654897b073ff02c7d644385975c717d05c9d25b215fa59", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Unless", control_token: "unless"},
  {id: "unless-top-level", file: "unless-top-level.cr", context: "top_level", bytes: 94, sha256: "12143ee55e33f3f3ad715fc1ef12beea8062b94b624b4ee2153a964fb6a0fe24", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Unless", control_token: "unless"},
  {id: "unless-free-function", file: "unless-free-function.cr", context: "free_function", bytes: 144, sha256: "af556c51915eb5cda0ec847a9478eb8014b0286cbc40fa17612dfc812dfc00b3", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Unless", control_token: "unless"},
  {id: "unless-callback", file: "unless-callback.cr", context: "callback", bytes: 128, sha256: "7c68afcacca32953539aa63db1c993146754e5954457bf077f24c52104c9ee06", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Unless", control_token: "unless"},
  {id: "unless-enclosing-loop", file: "unless-enclosing-loop.cr", context: "enclosing_loop", bytes: 254, sha256: "37f8c844bcae2f67e46c00e9b4130e20ffdf7b9fcebfad16dd8455bccea6b67e", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Unless", control_token: "unless"},
  {id: "break-method", file: "break-method.cr", context: "method", bytes: 134, sha256: "e2daa6c8263a216927320c18620cf7e9c51be0aca0234357b7ca9692c1fd72bb", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Break", control_token: "break"},
  {id: "break-top-level", file: "break-top-level.cr", context: "top_level", bytes: 55, sha256: "8577a327e408f60917a8407cbb88370108b0b54d3b7191d0bd6354ecce33a712", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Break", control_token: "break"},
  {id: "break-free-function", file: "break-free-function.cr", context: "free_function", bytes: 97, sha256: "cdfa251ca925e3890934e662e7a180a1445e8e245b04d9bfa9ea5c827876b500", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Break", control_token: "break"},
  {id: "break-callback", file: "break-callback.cr", context: "callback", bytes: 81, sha256: "9c3c1c1e7314ccbd11a374928d2a3fa68ae4629abc700c300641f92333e53224", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Break", control_token: "break"},
  {id: "break-enclosing-loop", file: "break-enclosing-loop.cr", context: "enclosing_loop", bytes: 191, sha256: "f4c5c31f5f9f000e7fd0044f44cc6561665221eeab70d7faa4045a33464abb79", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Break", control_token: "break"},
  {id: "next-method", file: "next-method.cr", context: "method", bytes: 133, sha256: "d7698fe4dc5272349975bef7e2097e50c1291758718d6ed32773e579b879773c", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Next", control_token: "next"},
  {id: "next-top-level", file: "next-top-level.cr", context: "top_level", bytes: 54, sha256: "62e9b3d00efe01a3bcc0bf3d7c0c4c93dc3df2d4c3e5d870bc581debeb208432", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Next", control_token: "next"},
  {id: "next-free-function", file: "next-free-function.cr", context: "free_function", bytes: 96, sha256: "02a7b711e968908615e3c7bb7cd9c93dad6353f3943abe6bf306fe0aff9219a9", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Next", control_token: "next"},
  {id: "next-callback", file: "next-callback.cr", context: "callback", bytes: 80, sha256: "51da2bf54f7ebd8c5a531c62b6ef3ad7affe57c2379f148be9748d56e94738d0", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Next", control_token: "next"},
  {id: "next-enclosing-loop", file: "next-enclosing-loop.cr", context: "enclosing_loop", bytes: 190, sha256: "248c633994f16eb14b10ed098a168293473874925bcfed9d5b0f04eaa4b2f31b", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "Next", control_token: "next"},
  {id: "semicolon-before-case", file: "semicolon-before-case.cr", context: "method-control", bytes: 119, sha256: "72a9db8c39e3264a633cc6fef455483965c6d23158582af1377c43634c1e9ac7", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "semicolon-after-case", file: "semicolon-after-case.cr", context: "method-control", bytes: 129, sha256: "b448b0c1f134102927559e24db3c8bbee7e907b6404a32e456144cdd8fa21a43", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "semicolon-before-nested-case-control", file: "semicolon-before-nested-case-control.cr", context: "method-control", bytes: 166, sha256: "b9226f4265ef6ff3230d8228d489a4bc471df1cbb670034e22f95c04fb808b93", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "receiver-root-if-case", file: "receiver-root-if-case.cr", context: "direct-self method", bytes: 173, sha256: "8744ac6ad67a4bcc817e3d808cb94e253528a06298793aa63e5b61c55fb22617", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "receiver-root-unless-case", file: "receiver-root-unless-case.cr", context: "direct-self method", bytes: 177, sha256: "e1f231274f75f1f2fd6cb6f82d55c359c283ed03d53da024e77b4b7f0ea70311", candidate_expectation: "Complete", expected_case_nodes: 1, control_kind: "", control_token: ""},
  {id: "receiver-arm-if-nested-case", file: "receiver-arm-if-nested-case.cr", context: "direct-self Case arm", bytes: 240, sha256: "e016b107ff0225e0836824eabfbc1774f4575808300f35d56d965140d76eb625", candidate_expectation: "Complete", expected_case_nodes: 2, control_kind: "", control_token: ""},
  {id: "receiver-arm-unless-nested-case", file: "receiver-arm-unless-nested-case.cr", context: "direct-self Case arm", bytes: 244, sha256: "e05989c0ddeb7577ad992a9117191391d9fc4617ba2d42e3a8a24447974e7a72", candidate_expectation: "Complete", expected_case_nodes: 2, control_kind: "", control_token: ""},
] of CaseControlFixture

private def case_control_parse(source : String, label : String) : {AdamasV2::SourceRevision, AdamasV2::ParseResult}
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("case-control-contract", "mem://case-control-contract/#{label}", "root"),
    source.to_slice
  )
  {revision, AdamasV2::Parser.new(revision).parse}
end

private def case_control_assert_host_refusal!(source : String, revision : AdamasV2::SourceRevision, result : AdamasV2::ParseResult, message : String, start_byte : Int64, end_byte : Int64, source_slice : String, label : String) : Nil
  result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
  result.tree.should be_nil, label
  result.root.should be_nil, label
  issue = result.issue.not_nil!
  issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), label
  issue.message.should eq(message), label
  range = issue.range.as(AdamasV2::SourceSpan)
  range.start_byte.should eq(start_byte), label
  range.end_byte.should eq(end_byte), label
  case_control_text(revision, range).should eq(source_slice), label
end

private def case_control_text(revision : AdamasV2::SourceRevision, span : AdamasV2::SourceSpan) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def case_control_kind(name : String) : AdamasV2::SyntaxNodeKind
  case name
  when "If"     then AdamasV2::SyntaxNodeKind::If
  when "Unless" then AdamasV2::SyntaxNodeKind::Unless
  when "Return" then AdamasV2::SyntaxNodeKind::Return
  when "Break"  then AdamasV2::SyntaxNodeKind::Break
  when "Next"   then AdamasV2::SyntaxNodeKind::Next
  else
    raise "unknown control kind #{name}"
  end
end

private def case_control_parent(tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode) : AdamasV2::SyntaxNode?
  tree.nodes.find { |candidate| candidate.children.includes?(node.ref) }
end

private def case_control_assert_transfer_ancestry!(tree : AdamasV2::SyntaxTree, transfer : AdamasV2::SyntaxNode, label : String) : Nil
  current = transfer
  body = nil.as(AdamasV2::SyntaxNode?)
  while parent = case_control_parent(tree, current)
    if parent.kind == AdamasV2::SyntaxNodeKind::WhenBody
      body = parent
      break
    end
    current = parent
  end

  arm = case_control_parent(tree, body.not_nil!).not_nil!
  arm.kind.should eq(AdamasV2::SyntaxNodeKind::WhenArm), label
  case_node = case_control_parent(tree, arm).not_nil!
  case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case), label
  case_node.children.should contain(arm.ref), label
end

private def case_control_order!(nodes : Array(AdamasV2::SyntaxNode), label : String) : Nil
  nodes.each_with_index do |node, index|
    next if index == nodes.size - 1
    nodes[index + 1].span.start_byte.should be >= node.span.end_byte, label
  end
end

private def case_control_assert_case!(revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, node : AdamasV2::SyntaxNode, label : String) : Nil
  node.kind.should eq(AdamasV2::SyntaxNodeKind::Case), label
  ending = node.end_span.not_nil!
  case_control_text(revision, ending).should eq("end"), label
  node.span.end_byte.should eq(ending.end_byte), label
  source_text = case_control_text(revision, node.span)
  source_text.starts_with?("case").should be_true, label
  source_text.ends_with?("end").should be_true, label

  children = node.children.map { |ref| tree.resolve(ref) }
  children.size.should be >= 2, label
  case_control_order!(children, label)
  children[0].kind.should_not eq(AdamasV2::SyntaxNodeKind::WhenArm), label
  children[0].kind.should_not eq(AdamasV2::SyntaxNodeKind::ElseArm), label
  arms = children.select { |child| child.kind == AdamasV2::SyntaxNodeKind::WhenArm }
  else_arms = children.select { |child| child.kind == AdamasV2::SyntaxNodeKind::ElseArm }
  arms.should_not be_empty, label
  else_arms.size.should be <= 1, label
  if else_arm = else_arms.first?
    children.last.ref.should eq(else_arm.ref), label
  end

  children.skip(1).each do |arm_or_else|
    if arm_or_else.kind == AdamasV2::SyntaxNodeKind::WhenArm
      parts = arm_or_else.children.map { |ref| tree.resolve(ref) }
      parts.size.should eq(2), label
      header = parts[0]
      body = parts[1]
      header.kind.should eq(AdamasV2::SyntaxNodeKind::WhenHeader), label
      body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
      header.span.start_byte.should eq(arm_or_else.span.start_byte), label
      body.span.end_byte.should eq(arm_or_else.span.end_byte), label
      case_control_text(revision, header.span).starts_with?("when").should be_true, label
      header.children.should_not be_empty, label
      body_nodes = body.children.map { |ref| tree.resolve(ref) }
      body_nodes.should_not be_empty, label
      case_control_order!(body_nodes, label)
    else
      arm_or_else.kind.should eq(AdamasV2::SyntaxNodeKind::ElseArm), label
      keyword = arm_or_else.name_span.not_nil!
      case_control_text(revision, keyword).should eq("else"), label
      arm_or_else.children.should_not be_empty, label
      else_nodes = arm_or_else.children.map { |ref| tree.resolve(ref) }
      case_control_order!(else_nodes, label)
    end
  end
end

private def case_control_assert_host!(tree : AdamasV2::SyntaxTree, case_node : AdamasV2::SyntaxNode, context : String, label : String) : Nil
  enclosing = tree.nodes.select do |node|
    node.span.start_byte <= case_node.span.start_byte && node.span.end_byte >= case_node.span.end_byte
  end
  case context
  when "method"
    enclosing.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef }.should be_true, label
  when "top_level"
    enclosing.any? { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::MethodDef, AdamasV2::SyntaxNodeKind::FunctionDef) }.should be_false, label
  when "free_function"
    enclosing.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::FunctionDef }.should be_true, label
  when "callback"
    block = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::Block && node.children.includes?(case_node.ref)
    end
    block = block.not_nil!
    block.block_parameters.map(&.name).should eq(["flag"]), label
    parameter = block.block_parameters.first
    case_control_text(tree.revision, parameter.name_span).should eq("flag"), label
    subject = tree.resolve(case_node.children.first)
    subject.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
    subject.name.should eq("flag"), label
    case_control_text(tree.revision, subject.span).should eq("flag"), label
    wrapper = tree.nodes.find do |node|
      node.kind == AdamasV2::SyntaxNodeKind::CallWithBlock && node.children.includes?(block.ref)
    end
    wrapper = wrapper.not_nil!
    wrapper.children.size.should eq(2), label
    tree.resolve(wrapper.children[0]).kind.should eq(AdamasV2::SyntaxNodeKind::Call), label
    tree.resolve(wrapper.children[1]).ref.should eq(block.ref), label
  when "enclosing_loop"
    enclosing.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef }.should be_true, label
    enclosing.any? { |node| node.kind == AdamasV2::SyntaxNodeKind::While }.should be_true, label
  when "method-control"
    enclosing.any? { |node| node.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless) }.should be_true, label
  when "direct-self method"
    method_node = enclosing.find { |node| node.kind == AdamasV2::SyntaxNodeKind::MethodDef }.not_nil!
    receiver = method_node.children.map { |ref| tree.resolve(ref) }.find do |child|
      child.kind == AdamasV2::SyntaxNodeKind::MethodSelfReceiver
    end
    receiver.should_not be_nil, label
  when "existing measured positive baseline"
    # The baseline rows intentionally retain their measured historic owner forms.
  else
    raise "unknown Case control context #{context}"
  end
end

private def case_control_assert_receiver_arm_hosts!(tree : AdamasV2::SyntaxTree, case_nodes : Array(AdamasV2::SyntaxNode), label : String) : Nil
  case_nodes.size.should eq(2), label
  outer = case_nodes.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
  inner = case_nodes.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
  outer.ref.should_not eq(inner.ref), label
  outer.span.start_byte.should be < inner.span.start_byte, label
  outer.span.end_byte.should be > inner.span.end_byte, label

  method = tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::MethodDef &&
      node.span.start_byte <= outer.span.start_byte && node.span.end_byte >= outer.span.end_byte
  end.not_nil!
  method.children.map { |ref| tree.resolve(ref) }.any? do |child|
    child.kind == AdamasV2::SyntaxNodeKind::MethodSelfReceiver
  end.should be_true, label
  method_body = method.children.map { |ref| tree.resolve(ref) }.find do |child|
    child.kind == AdamasV2::SyntaxNodeKind::MethodBody
  end.not_nil!
  case_control_parent(tree, method_body).not_nil!.ref.should eq(method.ref), label
  case_control_parent(tree, outer).not_nil!.ref.should eq(method_body.ref), label

  control = case_control_parent(tree, inner).not_nil!
  control.kind.in?(AdamasV2::SyntaxNodeKind::If, AdamasV2::SyntaxNodeKind::Unless).should be_true, label
  control.children.size.should eq(3), label
  tree.resolve(control.children[1]).ref.should eq(inner.ref), label
  case_control_parent(tree, inner).not_nil!.ref.should eq(control.ref), label

  arm_body = case_control_parent(tree, control).not_nil!
  arm_body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
  outer_arm = outer.children.skip(1).map { |ref| tree.resolve(ref) }.find do |arm|
    arm.kind == AdamasV2::SyntaxNodeKind::WhenArm &&
      arm.children.any? { |ref| tree.resolve(ref).ref == arm_body.ref }
  end
  outer_arm.should_not be_nil, label
  arm_body.children.should contain(control.ref), label
end

private def case_control_assert_unless_else!(source : String, revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, label : String) : Nil
  start = source.index("unless").not_nil!.to_i64
  control = tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::Unless && node.span.start_byte == start
  end.not_nil!
  control.children.size.should eq(3), label
  ending = control.end_span.not_nil!
  case_control_text(revision, ending).should eq("end"), label
  control.span.start_byte.should eq(start), label
  control.span.end_byte.should eq(ending.end_byte), label
  unless_source = case_control_text(revision, control.span)
  unless_source.starts_with?("unless ").should be_true, label
  unless_source.ends_with?("end").should be_true, label

  children = control.children.map { |ref| tree.resolve(ref) }
  condition = children[0]
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
  condition.name.should eq("flag"), label
  case_control_text(revision, condition.span).should eq("flag"), label
  then_value = children[1]
  then_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
  case_control_text(revision, then_value.span).should eq("1"), label
  else_value = children[2]
  else_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
  case_control_text(revision, else_value.span).should eq("2"), label

  body = case_control_parent(tree, control).not_nil!
  body.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
  arm = tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::WhenArm && node.children.includes?(body.ref)
  end.not_nil!
  case_node = tree.nodes.find do |node|
    node.kind == AdamasV2::SyntaxNodeKind::Case && node.children.includes?(arm.ref)
  end.not_nil!
  case_control_assert_case!(revision, tree, case_node, label)
  body.children.should contain(control.ref), label
end

private def case_control_assert_standalone_if!(source : String, revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, label : String) : Nil
  control = tree.resolve(tree.root)
  control.kind.should eq(AdamasV2::SyntaxNodeKind::If), label
  control.children.size.should eq(3), label
  control.span.start_byte.should eq(0_i64), label
  case_control_text(revision, control.span).should eq(source.chomp("\n")), label
  ending = control.end_span.not_nil!
  case_control_text(revision, ending).should eq("end"), label
  control.span.end_byte.should eq(ending.end_byte), label

  condition = tree.resolve(control.children[0])
  condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral), label
  case_control_text(revision, condition.span).should eq("true"), label
  then_value = tree.resolve(control.children[1])
  then_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
  case_control_text(revision, then_value.span).should eq("1"), label
  otherwise = tree.resolve(control.children[2])
  otherwise.kind.should eq(AdamasV2::SyntaxNodeKind::Nop), label
  otherwise.children.should be_empty, label
  otherwise.span.start_byte.should eq(ending.start_byte), label
  otherwise.span.end_byte.should eq(ending.start_byte), label
  tree.nodes.none? { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.should be_true, label
end

private def case_control_assert_action!(source : String, revision : AdamasV2::SourceRevision, tree : AdamasV2::SyntaxTree, row : CaseControlFixture, label : String) : Nil
  id = row[:id]
  kind_name = row[:control_kind]
  token = row[:control_token]
  start = source.index(token).not_nil!.to_i64
  action = tree.nodes.find do |node|
    node.kind == case_control_kind(kind_name) && node.span.start_byte == start
  end
  action = action.not_nil!
  case_control_text(revision, AdamasV2::SourceSpan.new(revision, start, start + token.bytesize)).should eq(token), label
  if kind_name.in?("Break", "Next")
    case_control_assert_transfer_ancestry!(tree, action, label)
  elsif id.in?("return-top-level", "return-callback", "return-enclosing-loop")
    action.children.size.should eq(1), label
    action.span.start_byte.should eq(start), label
    case_control_text(revision, action.span).should eq("return 1"), label
    value = tree.resolve(action.children.first)
    value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral), label
    case_control_text(revision, value.span).should eq("1"), label
    value.span.validate_for!(revision)
    action.span.validate_for!(revision)
    case_control_assert_transfer_ancestry!(tree, action, label) if id == "return-enclosing-loop"
  end

  if id.in?("if-callback", "unless-callback")
    action_condition = tree.resolve(action.children.first)
    action_condition.kind.should eq(AdamasV2::SyntaxNodeKind::Var), label
    action_condition.name.should eq("flag"), label
    case_control_text(revision, action_condition.span).should eq("flag"), label
  end
  cases = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }
  if id.starts_with?("receiver-root-")
    action.span.start_byte.should be < cases.first.span.start_byte, label
    action.span.end_byte.should be >= cases.first.span.end_byte, label
    body = case_control_parent(tree, cases.first).not_nil!
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions), label
    case_control_parent(tree, body).not_nil!.ref.should eq(action.ref), label
  elsif id.starts_with?("receiver-arm-")
    outer = cases.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    inner = cases.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    outer.span.start_byte.should be < action.span.start_byte, label
    outer.span.end_byte.should be > action.span.end_byte, label
    action.span.start_byte.should be < inner.span.start_byte, label
    action.span.end_byte.should be >= inner.span.end_byte, label
    case_control_parent(tree, action).not_nil!.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
    body = tree.resolve(action.children[1])
    body.kind.should eq(AdamasV2::SyntaxNodeKind::Expressions), label
    body.children.size.should eq(1), label
    tree.resolve(body.children.first).ref.should eq(inner.ref), label
    case_control_parent(tree, body).not_nil!.ref.should eq(action.ref), label
    case_control_parent(tree, inner).not_nil!.ref.should eq(body.ref), label
  else
    parent = case_control_parent(tree, action)
    parent.should_not be_nil, label
    parent.not_nil!.kind.should eq(AdamasV2::SyntaxNodeKind::WhenBody), label
  end
end

describe "Case control boundary under common Case grammar" do
  CASE_CONTROL_FIXTURES.size.should eq(34)

  CASE_CONTROL_FIXTURES.each do |row|
    it "#{row[:id]}: source-authentic Case/control structure for #{row[:candidate_expectation]}" do
      id = row[:id]
      source = File.read(File.join(CASE_CONTROL_PACKET_ROOT, row[:file]))
      Digest::SHA256.hexdigest(source).should eq(row[:sha256]), id
      source.bytesize.should eq(row[:bytes]), id

      revision, result = case_control_parse(source, id)
      issue = result.issue.try { |entry| "#{entry.code}: #{entry.message}" } || "none"
      case row[:candidate_expectation]
      when "Unsupported"
        result.status.should eq(AdamasV2::ParseStatus::Unsupported), issue
        result.issue.should_not be_nil
        result.issue.not_nil!.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax), issue
        result.tree.should be_nil
        result.root.should be_nil
        if row[:context] == "callback" && row[:control_kind] == "Return"
          token = row[:control_token]
          start = source.index(token).not_nil!.to_i64
          case_control_assert_host_refusal!(
            source,
            revision,
            result,
            "keyword expression is outside the method expression slice",
            start,
            start + token.bytesize.to_i64,
            token,
            id
          )
        else
          token = row[:control_token]
          start = source.index(token).not_nil!.to_i64
          range = result.issue.not_nil!.range.as(AdamasV2::SourceSpan)
          range.start_byte.should eq(start), issue
          if row[:id] == "return-enclosing-loop"
            range.end_byte.should be >= start + token.bytesize
            range.end_byte.should be <= source.bytesize
            case_control_text(revision, range).should start_with(token)
          else
            range.end_byte.should eq(start + token.bytesize), issue
          end
        end
      when "Complete"
        result.status.should eq(AdamasV2::ParseStatus::Complete), issue
        result.issue.should be_nil
        tree = result.tree.not_nil!
        case_nodes = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }
        case_nodes.size.should eq(row[:expected_case_nodes]), id
        case_nodes.each do |case_node|
          case_control_assert_case!(revision, tree, case_node, id)
        end
        if id.starts_with?("receiver-arm-")
          case_control_assert_receiver_arm_hosts!(tree, case_nodes, id)
        else
          case_nodes.each do |case_node|
            case_control_assert_host!(tree, case_node, row[:context], id)
          end
        end

        if !row[:control_kind].empty?
          case_control_assert_action!(source, revision, tree, row, id)
        end
        if id.in?("unless-top-level", "unless-free-function")
          case_control_assert_unless_else!(source, revision, tree, id)
        end
      else
        raise "unknown expected candidate status #{row[:candidate_expectation]} for #{id}"
      end
    end
  end

  it "accepts a standalone If and a top-level do block with owned parameter binding" do
    if_source = "if true\n  1\nend\n"
    if_revision, if_result = case_control_parse(if_source, "no-case-if-without-else")
    if_result.status.should eq(AdamasV2::ParseStatus::Complete), if_result.issue.try(&.message)
    if_result.issue.should be_nil
    case_control_assert_standalone_if!(if_source, if_revision, if_result.tree.not_nil!, "no-case-if-without-else")

    callback_source = "[true].each do |flag|\n  1\nend\n"
    callback_revision, callback_result = case_control_parse(callback_source, "no-case-top-level-each-do")
    callback_result.status.should eq(AdamasV2::ParseStatus::Complete), callback_result.issue.try(&.message)
    callback_result.issue.should be_nil
    callback_tree = callback_result.tree.not_nil!
    callback_wrapper = callback_tree.resolve(callback_tree.root)
    callback_wrapper.kind.should eq(AdamasV2::SyntaxNodeKind::CallWithBlock)
    callback_wrapper.children.size.should eq(2)
    callback_call = callback_tree.resolve(callback_wrapper.children[0])
    callback_call.kind.should eq(AdamasV2::SyntaxNodeKind::Call)
    callback_call.name.should eq("each")
    callback_block = callback_tree.resolve(callback_wrapper.children[1])
    callback_block.kind.should eq(AdamasV2::SyntaxNodeKind::Block)
    callback_block.block_parameters.map(&.name).should eq(["flag"])
    callback_block.children.size.should eq(1)
    callback_value = callback_tree.resolve(callback_block.children.first)
    callback_value.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    case_control_text(callback_revision, callback_value.span).should eq("1")
    case_control_text(callback_revision, callback_wrapper.span).should eq(callback_source.chomp("\n"))
  end
end

private def case_control_composition_fixture(file : String, bytes : Int32, sha256 : String) : String
  source = File.read(File.join(CASE_COMPOSITION_ROOT, file))
  source.bytesize.should eq(bytes)
  Digest::SHA256.hexdigest(source).should eq(sha256)
  source
end

describe "Case composition in ordinary expression slots" do
  # These three exact sources were checked against the bounded Pin composition
  # packet; the repo tests assert source and public-tree structure directly.

  it "uses a nested Case as the outer Case subject" do
    source = case_control_composition_fixture(
      "case_01_nested_case_as_subject.cr",
      63,
      "3af3865572d82bf216e425c709bbbe395877c50aca520556c0b411ba88d6e832"
    )
    revision, result = case_control_parse(source, "nested-case-subject")
    issue = result.issue.try(&.message)
    result.status.should eq(AdamasV2::ParseStatus::Complete), issue
    result.issue.should be_nil
    tree = result.tree.not_nil!
    cases = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }
    cases.size.should eq(2)
    outer = cases.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    inner = cases.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    case_control_assert_case!(revision, tree, outer, "nested-case-subject outer")
    case_control_assert_case!(revision, tree, inner, "nested-case-subject inner")
    case_control_text(revision, outer.span).should eq(source)
    case_control_text(revision, inner.span).should eq("case value\nwhen 1\n  2\nelse\n  3\nend")
    tree.resolve(outer.children.first).ref.should eq(inner.ref)
    case_control_parent(tree, inner).not_nil!.ref.should eq(outer.ref)
  end

  it "keeps a grouped nested Case in the outer subject slot" do
    source = case_control_composition_fixture(
      "case_02_grouped_nested_case_subject.cr",
      65,
      "535ab26e391206e46806a010351b2bd801ced958e383f09c0ada588a71797810"
    )
    revision, result = case_control_parse(source, "grouped-nested-case-subject")
    issue = result.issue.try(&.message)
    result.status.should eq(AdamasV2::ParseStatus::Complete), issue
    result.issue.should be_nil
    tree = result.tree.not_nil!
    cases = tree.nodes.select { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }
    cases.size.should eq(2)
    outer = cases.max_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    inner = cases.min_by { |node| node.span.end_byte - node.span.start_byte }.not_nil!
    case_control_assert_case!(revision, tree, outer, "grouped nested subject outer")
    case_control_assert_case!(revision, tree, inner, "grouped nested subject inner")
    group = tree.resolve(outer.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    case_control_text(revision, group.span).should eq("(case value\nwhen 1\n  2\nelse\n  3\nend)")
    group.children.size.should eq(1)
    tree.resolve(group.children.first).ref.should eq(inner.ref)
    case_control_parent(tree, group).not_nil!.ref.should eq(outer.ref)
    case_control_parent(tree, inner).not_nil!.ref.should eq(group.ref)
  end

  it "keeps a grouped Case as the direct call argument" do
    source = case_control_composition_fixture(
      "case_03_grouped_case_call_argument.cr",
      45,
      "b0a081ae98c9e93f509c3d48e12159b2d603b5ba0b176adfe02ce9e20bd035ce"
    )
    revision, result = case_control_parse(source, "grouped-case-call-argument")
    issue = result.issue.try(&.message)
    result.status.should eq(AdamasV2::ParseStatus::Complete), issue
    result.issue.should be_nil
    tree = result.tree.not_nil!
    calls = tree.nodes.select do |node|
      node.kind == AdamasV2::SyntaxNodeKind::Call && node.name == "consume"
    end
    calls.size.should eq(1)
    call = calls.first
    call.call_form.should eq(AdamasV2::CallForm::ParenthesizedDirect)
    case_control_text(revision, call.name_span.not_nil!).should eq("consume")
    case_control_text(revision, call.span).should eq(source)
    call.children.size.should eq(1)
    group = tree.resolve(call.children.first)
    group.kind.should eq(AdamasV2::SyntaxNodeKind::ExpressionsParen)
    case_control_text(revision, group.span).should eq("(case value\nwhen 1\n  2\nelse\n  3\nend)")
    group.children.size.should eq(1)
    case_node = tree.resolve(group.children.first)
    case_node.kind.should eq(AdamasV2::SyntaxNodeKind::Case)
    case_control_parent(tree, group).not_nil!.ref.should eq(call.ref)
    case_control_parent(tree, case_node).not_nil!.ref.should eq(group.ref)
    case_control_assert_case!(revision, tree, case_node, "grouped Case call argument")
  end
end

describe "Case wrong-child publication falsifier" do
  it "accepts an unchanged rebase and rejects moving a real WhenArm into the subject slot" do
    source = File.read(File.join(CASE_PRIMARY_FIXTURE_ROOT, "01-nominal-method.cr"))
    revision, result = case_control_parse(source, "case-wrong-child")
    result.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = result.tree.not_nil!
    rebased = AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, tree.nodes)
    rebased.node_count.should eq(tree.node_count)

    case_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.not_nil!
    case_node.children.size.should be >= 3
    reordered = [case_node.children[1], case_node.children[0]] + case_node.children[2..]
    forged_nodes = tree.nodes.map do |node|
      if node.ref == case_node.ref
        AdamasV2::SyntaxNode.new(
          node.ref, node.kind, node.span, node.name, node.value, reordered,
          call_form: node.call_form,
          name_span: node.name_span,
          path_is_absolute: node.path_is_absolute,
          is_struct: node.is_struct,
          is_abstract: node.is_abstract,
          visibility: node.visibility,
          end_span: node.end_span,
          integer_literal: node.integer_literal,
          block_parameters: node.block_parameters,
          header_span: node.header_span
        )
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, forged_nodes)
    end
  end

  it "accepts an unchanged rebase and rejects borrowing another real end token for Case" do
    source = File.read(File.join(CASE_PRIMARY_FIXTURE_ROOT, "01-nominal-method.cr"))
    revision, result = case_control_parse(source, "case-borrowed-end-token")
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    tree = result.tree.not_nil!
    AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, tree.nodes).node_count.should eq(tree.node_count)

    case_node = tree.nodes.find { |node| node.kind == AdamasV2::SyntaxNodeKind::Case }.not_nil!
    original_end = case_node.end_span.not_nil!
    borrowed_start = source.index("end", original_end.end_byte.to_i).not_nil!.to_i64
    borrowed_end = AdamasV2::SourceSpan.new(revision, borrowed_start, borrowed_start + 3)
    case_control_text(revision, original_end).should eq("end")
    case_control_text(revision, borrowed_end).should eq("end")
    borrowed_end.should_not eq(original_end)
    borrowed_end.start_byte.should be > case_node.span.end_byte

    forged_nodes = tree.nodes.map do |node|
      if node.ref == case_node.ref
        AdamasV2::SyntaxNode.new(
          node.ref, node.kind, node.span, node.name, node.value, node.children,
          call_form: node.call_form,
          name_span: node.name_span,
          path_is_absolute: node.path_is_absolute,
          is_struct: node.is_struct,
          is_abstract: node.is_abstract,
          visibility: node.visibility,
          end_span: borrowed_end,
          integer_literal: node.integer_literal,
          block_parameters: node.block_parameters,
          header_span: node.header_span
        )
      else
        node
      end
    end
    expect_raises(ArgumentError) do
      AdamasV2::SyntaxTree.new(revision, tree.arena_id, tree.root, forged_nodes)
    end
  end
end
