require "../spec_helper"
require "../../src/adamas_v2"
require "set"

private def include_member_guard_parse(source : String, label : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("include-member-guard", "mem://include-member-guard/#{label}", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def include_member_guard_path_text(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : String
  path = tree.resolve(ref)
  prefix = path.path_is_absolute ? "::" : ""
  prefix + path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.join("::")
end

private def include_member_guard_source_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def include_member_guard_assert_mixin(
  source : String,
  label : String,
  expected_kind : String,
  keyword : String,
  target_kind : String,
  target_text : String,
  owner_kind : String,
) : Nil
  parsed = include_member_guard_parse(source, label)
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{parsed.issue.try(&.message)}"
  tree = parsed.tree.not_nil!
  mixin = tree.nodes.find { |node| node.kind.to_s == expected_kind }.not_nil!
  mixin.children.size.should eq(1)
  mixin.span.start_byte.should eq(source.index(keyword).not_nil!.to_i64)
  target = tree.resolve(mixin.children.first)
  target.kind.to_s.should eq(target_kind)
  include_member_guard_source_text(source, target.span).should eq(target_text)
  mixin.span.end_byte.should eq(target.span.end_byte)
  if target.kind.var?
    target.name.should eq("self")
    target.children.should be_empty
  elsif target.kind.path?
    include_member_guard_path_text(tree, target.ref).should eq(target_text)
  end

  body = tree.nodes.find do |node|
    node.kind.nominal_body? && node.children.includes?(mixin.ref)
  end.not_nil!
  owner = tree.nodes.find do |node|
    node.kind.in?(AdamasV2::SyntaxNodeKind::ClassDef, AdamasV2::SyntaxNodeKind::ModuleDef) &&
      node.children.last? == body.ref
  end.not_nil!
  owner.kind.to_s.should eq(owner_kind)
end

private def include_member_guard_clone(
  tree : AdamasV2::SyntaxTree,
  span_overrides : Hash(Int64, AdamasV2::SourceSpan),
  name_overrides : Hash(Int64, String),
  child_overrides : Hash(Int64, Array(Int64)) = {} of Int64 => Array(Int64),
  kind_overrides : Hash(Int64, AdamasV2::SyntaxNodeKind) = {} of Int64 => AdamasV2::SyntaxNodeKind,
) : AdamasV2::SyntaxTree
  arena = AdamasV2::ArenaId.create(tree.revision, "include-member-guard-forgery")
  clones = [] of AdamasV2::SyntaxNode
  tree.nodes.each do |node|
    ref = AdamasV2::NodeRef.new(arena, node.ref.index)
    child_indices = child_overrides[node.ref.index]? || node.children.map(&.index)
    children = child_indices.map { |index| AdamasV2::NodeRef.new(arena, index) }
    span = span_overrides[node.ref.index]? || node.span
    name = name_overrides[node.ref.index]? || node.name
    kind = kind_overrides[node.ref.index]? || node.kind
    clones << AdamasV2::SyntaxNode.new(
      ref,
      kind,
      span,
      name,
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
  AdamasV2::SyntaxTree.new(
    tree.revision,
    arena,
    AdamasV2::NodeRef.new(arena, tree.root.index),
    clones
  )
end

private def include_member_guard_clone_omitting_subtree(
  tree : AdamasV2::SyntaxTree,
  omitted_root : AdamasV2::NodeRef,
  span_overrides : Hash(Int64, AdamasV2::SourceSpan) = {} of Int64 => AdamasV2::SourceSpan,
) : AdamasV2::SyntaxTree
  omitted = Set(Int64).new
  pending = [omitted_root.index]
  nodes = tree.nodes
  until pending.empty?
    index = pending.pop
    next unless omitted.add?(index)
    nodes[index.to_i32].children.each { |child| pending << child.index }
  end

  arena = AdamasV2::ArenaId.create(tree.revision, "include-member-guard-omitted-subtree")
  remapped = {} of Int64 => Int64
  nodes.each do |node|
    remapped[node.ref.index] = remapped.size.to_i64 unless omitted.includes?(node.ref.index)
  end

  clones = [] of AdamasV2::SyntaxNode
  nodes.each do |node|
    next if omitted.includes?(node.ref.index)
    ref = AdamasV2::NodeRef.new(arena, remapped[node.ref.index])
    children = node.children.reject { |child| omitted.includes?(child.index) }.map do |child|
      AdamasV2::NodeRef.new(arena, remapped[child.index])
    end
    span = span_overrides[node.ref.index]? || node.span
    clones << AdamasV2::SyntaxNode.new(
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

  AdamasV2::SyntaxTree.new(
    tree.revision,
    arena,
    AdamasV2::NodeRef.new(arena, remapped[tree.root.index]),
    clones
  )
end

private class IncludeMemberGuardTreeBuilder
  getter revision : AdamasV2::SourceRevision
  @arena : AdamasV2::ArenaId
  @nodes : Array(AdamasV2::SyntaxNode) = [] of AdamasV2::SyntaxNode

  def initialize(source : String, label : String)
    @revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("include-member-guard", "mem://include-member-guard/#{label}", "root"),
      source.to_slice
    )
    @arena = AdamasV2::ArenaId.create(@revision, "include-member-guard-manual-tree")
  end

  def span(start_byte : Int64, end_byte : Int64) : AdamasV2::SourceSpan
    AdamasV2::SourceSpan.new(@revision, start_byte, end_byte)
  end

  def append(
    kind : AdamasV2::SyntaxNodeKind,
    node_span : AdamasV2::SourceSpan,
    children : Array(AdamasV2::NodeRef) = [] of AdamasV2::NodeRef,
    name : String? = nil,
    end_span : AdamasV2::SourceSpan? = nil,
  ) : AdamasV2::NodeRef
    ref = AdamasV2::NodeRef.new(@arena, @nodes.size.to_i64)
    @nodes << AdamasV2::SyntaxNode.new(
      ref, kind, node_span, name, nil, children, nil, nil, false, false, false, nil, end_span
    )
    ref
  end

  def path(spelling : String, start_byte : Int64) : AdamasV2::NodeRef
    node_span = span(start_byte, start_byte + spelling.bytesize.to_i64)
    segment = append(AdamasV2::SyntaxNodeKind::PathSegment, node_span, name: spelling)
    append(AdamasV2::SyntaxNodeKind::Path, node_span, [segment])
  end

  def finish(root : AdamasV2::NodeRef) : AdamasV2::SyntaxTree
    AdamasV2::SyntaxTree.new(@revision, @arena, root, @nodes)
  end
end

private def include_member_guard_reject_comment_keyword_donor : Nil
  source = "class Cell\n  # include Fake\nend\n"
  builder = IncludeMemberGuardTreeBuilder.new(source, "comment-keyword-donor")
  class_start = source.index("class").not_nil!.to_i64
  class_name_start = source.index("Cell").not_nil!.to_i64
  include_start = source.index("include Fake").not_nil!.to_i64
  target_start = include_start + "include ".bytesize.to_i64
  target_end = target_start + "Fake".bytesize.to_i64
  end_start = source.rindex("end").not_nil!.to_i64

  include_span = builder.span(include_start, target_end)
  target = builder.path("Fake", target_start)
  include_node = builder.append(AdamasV2::SyntaxNodeKind::Include, include_span, [target])
  body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, include_span, [include_node])
  owner_name = builder.path("Cell", class_name_start)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    builder.span(class_start, end_start + "end".bytesize.to_i64),
    [owner_name, body],
    end_span: builder.span(end_start, end_start + "end".bytesize.to_i64)
  )

  error = expect_raises(ArgumentError) { builder.finish(owner) }
  error.message.not_nil!.should contain("Include owner rejected the source or declaration corridor")
end

private def include_member_guard_reject_reparented_member : Nil
  source = "class Cell\n  include Lockable\nend\nclass Other\nend\n"
  parsed = include_member_guard_parse(source, "reparented-member")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  include_node = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
  source_body = tree.nodes.find do |node|
    node.kind.nominal_body? && node.children.includes?(include_node.ref)
  end.not_nil!
  other_owner = tree.nodes.find do |node|
    node.kind.class_def? && include_member_guard_path_text(tree, node.children.first) == "Other"
  end.not_nil!
  other_body = tree.resolve(other_owner.children.last)

  child_overrides = {
    source_body.ref.index => source_body.children.reject { |child| child == include_node.ref }.map(&.index),
    other_body.ref.index  => other_body.children.map(&.index) + [include_node.ref.index],
  }
  expect_raises(ArgumentError) do
    include_member_guard_clone(tree, {} of Int64 => AdamasV2::SourceSpan, {} of Int64 => String, child_overrides)
  end
end

private def include_member_guard_reject_omitted_method_and_if : Nil
  source = "class Cell\n  def hidden\n    if true\n      1\n    end\n  end\n  include Lockable\nend\n"
  parsed = include_member_guard_parse(source, "omitted-method-if")
  parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
  tree = parsed.tree.not_nil!
  omitted_method = tree.nodes.find { |node| node.kind.method_def? }.not_nil!
  include_node = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
  body = tree.nodes.find { |node| node.kind.nominal_body? && node.children.includes?(include_node.ref) }.not_nil!

  error = expect_raises(ArgumentError) do
    include_member_guard_clone_omitting_subtree(
      tree,
      omitted_method.ref,
      {body.ref.index => include_node.span}
    )
  end
  error.message.not_nil!.should contain("Include owner rejected the source or declaration corridor")
end

private def include_member_guard_reject_string_keyword_donor : Nil
  source = "class Cell\n  \"include Fake\"\nend\n"
  builder = IncludeMemberGuardTreeBuilder.new(source, "string-keyword-donor")
  class_start = source.index("class").not_nil!.to_i64
  class_name_start = source.index("Cell").not_nil!.to_i64
  include_start = source.index("include Fake").not_nil!.to_i64
  target_start = include_start + "include ".bytesize.to_i64
  target_end = target_start + "Fake".bytesize.to_i64
  end_start = source.rindex("end").not_nil!.to_i64

  include_span = builder.span(include_start, target_end)
  target = builder.path("Fake", target_start)
  include_node = builder.append(AdamasV2::SyntaxNodeKind::Include, include_span, [target])
  body = builder.append(AdamasV2::SyntaxNodeKind::NominalBody, include_span, [include_node])
  owner_name = builder.path("Cell", class_name_start)
  owner = builder.append(
    AdamasV2::SyntaxNodeKind::ClassDef,
    builder.span(class_start, end_start + "end".bytesize.to_i64),
    [owner_name, body],
    end_span: builder.span(end_start, end_start + "end".bytesize.to_i64)
  )

  error = expect_raises(ArgumentError) { builder.finish(owner) }
  error.message.not_nil!.should contain("Include owner rejected the source or declaration corridor")
end

private class IncludeMemberHirWorkspace
  getter root : String
  @owned : Bool = false
  @created : Bool = false

  def initialize
    @root = ""
    32.times do
      candidate = File.join(
        Dir.tempdir,
        "adamas-v2-include-hir-#{Process.pid}-#{Random::Secure.rand(UInt64)}"
      )
      begin
        Dir.mkdir(candidate, 0o700)
        @root = candidate
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive Include HIR fixture directory") unless @owned
  end

  def write_main(source : String) : Nil
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("Include HIR fixture workspace is not owned")
    end
    @created = true
    File.write(path, source)
  end

  def path : String
    File.expand_path("main.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned Include HIR fixture directory changed identity")
    end
    if @created
      main = path
      if File.symlink?(main) || File.file?(main)
        File.delete(main)
      elsif File.exists?(main)
        raise IO::Error.new("unexpected Include HIR fixture entry")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def include_member_guard_capture(workspace : IncludeMemberHirWorkspace) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "include-member-hir-workspace",
    resolution_root_id: "include-member-hir-resolution"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 2_i64,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 2_000, max_ast_depth: 128)
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: budget
  ).run(root_path: workspace.path)
end

private def include_member_guard_hir_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 2_000_i64,
    max_require_edges: 2_i64,
    max_events: 2_000_i64,
    max_unit_depth: 1,
    max_ast_depth: 128,
    max_total_source_bytes: 32_768_i64
  )
end

describe "direct nominal Include fail-closed guards" do
  it "rejects unsupported declaration positions, targets, and keyword gaps" do
    {
      {"top-level", "include Lockable\n"},
      {"method-body", "class Cell\n  def install\n    include Lockable\n  end\nend\n"},
      {"control-body", "class Cell\n  if true\n    include Lockable\n  end\nend\n"},
      {"enum-body", "enum State\n  include Lockable\nend\n"},
      {"visibility-wrapper", "class Cell\n  private include Lockable\nend\n"},
      # These roots remain outside the measured direct Path/GenericType slice.
      # Pin's union form is an operator Call, and its empty generic is accepted;
      # neither is asserted here as a Pin syntax rejection.
      {"union-root", "class Cell\n  include Enumerable | Readable\nend\n"},
      {"nullable-root", "class Cell\n  include Enumerable(T)?\nend\n"},
      {"grouped-root", "class Cell\n  include (Enumerable(T))\nend\n"},
      {"empty-generic", "class Cell\n  include Enumerable()\nend\n"},
      {"multiple-targets", "class Cell\n  include Lockable, Readable\nend\n"},
      {"missing-target", "class Cell\n  include\nend\n"},
      {"missing-member-separator", "class Cell include Lockable end\n"},
    }.each do |label, source|
      result = include_member_guard_parse(source, label)
      result.status.should eq(AdamasV2::ParseStatus::Unsupported), label
      result.tree.should be_nil
    end
  end

  it "admits source-authenticated Include and Extend forms in nominal body slots" do
    include_member_guard_assert_mixin(
      "class Cell\n  include self\nend\n",
      "include-self",
      "Include",
      "include",
      "Var",
      "self",
      "ClassDef"
    )
    include_member_guard_assert_mixin(
      "module M\n  extend self\nend\n",
      "extend-self",
      "Extend",
      "extend",
      "Var",
      "self",
      "ModuleDef"
    )
    include_member_guard_assert_mixin(
      "class Cell\n  extend Lockable\nend\n",
      "extend-path",
      "Extend",
      "extend",
      "Path",
      "Lockable",
      "ClassDef"
    )
    include_member_guard_assert_mixin(
      "module M\n  extend Helpers(Int32)\nend\n",
      "extend-generic",
      "Extend",
      "extend",
      "GenericType",
      "Helpers(Int32)",
      "ModuleDef"
    )
    include_member_guard_assert_mixin(
      "class Cell\n  include\n    Lockable\nend\n",
      "include-newline-gap",
      "Include",
      "include",
      "Path",
      "Lockable",
      "ClassDef"
    )
    include_member_guard_assert_mixin(
      "module M\n  extend # target follows\n    Helpers\nend\n",
      "extend-comment-gap",
      "Extend",
      "extend",
      "Path",
      "Helpers",
      "ModuleDef"
    )
  end

  it "rejects Include/Extend source-kind swaps and forged self targets" do
    {
      {"class Cell\n  include self\nend\n", "include-self-kind-swap", "Include", AdamasV2::SyntaxNodeKind::Extend},
      {"module M\n  extend self\nend\n", "extend-self-kind-swap", "Extend", AdamasV2::SyntaxNodeKind::Include},
    }.each do |source, label, original_kind, substituted_kind|
      parsed = include_member_guard_parse(source, label)
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      mixin = tree.nodes.find { |node| node.kind.to_s == original_kind }.not_nil!

      expect_raises(ArgumentError) do
        include_member_guard_clone(
          tree,
          {} of Int64 => AdamasV2::SourceSpan,
          {} of Int64 => String,
          {} of Int64 => Array(Int64),
          {mixin.ref.index => substituted_kind}
        )
      end
    end

    source = "class Cell\n  include self\nend\n"
    parsed = include_member_guard_parse(source, "forged-self-target")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
    tree = parsed.tree.not_nil!
    self_target = tree.nodes.find { |node| node.kind.var? && node.name == "self" }.not_nil!
    expect_raises(ArgumentError) do
      include_member_guard_clone(
        tree,
        {} of Int64 => AdamasV2::SourceSpan,
        {self_target.ref.index => "receiver"}
      )
    end
  end

  it "rejects an Include keyword borrowed from a comment" do
    include_member_guard_reject_comment_keyword_donor
  end

  it "rejects an authentic Include reparented to a different represented nominal body" do
    include_member_guard_reject_reparented_member
  end

  it "rejects an Include whose represented owner omits intervening method and conditional source" do
    include_member_guard_reject_omitted_method_and_if
  end

  it "rejects an Include keyword borrowed from a string literal" do
    include_member_guard_reject_string_keyword_donor
  end

  it "refuses Include and Extend from the captured project HIR method inventory" do
    {
      {"Include", "class Mutex\n  include Lockable\nend\n"},
      {"Extend", "module Mutex\n  extend Lockable\nend\n"},
    }.each do |expected_kind, source|
      workspace = IncludeMemberHirWorkspace.new
      begin
        workspace.write_main(source)
        parsed = include_member_guard_capture(workspace)
        parsed.readiness.ready_for_semantic_phase?.should be_true
        parsed.diagnostic_count.should eq(0)
        parsed.parses.size.should eq(1)
        parsed.parses.values.each do |result|
          result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
          result.tree.not_nil!.nodes.any? { |node| node.kind.to_s == expected_kind }.should be_true
        end

        inventory = AdamasV2::ProjectHirMethodInventory.build(parsed, include_member_guard_hir_budget)
        inventory.should be_a(AdamasV2::ProjectHirRejected)
        inventory.as(AdamasV2::ProjectHirRejected).code.should eq("UnsupportedCrossUnitHirShape")
      ensure
        workspace.remove
      end
    end
  end

  it "refuses selected Include and Extend nodes before native scalar output" do
    {
      {"Include", "class Mutex\n  include Lockable\nend\n"},
      {"Extend", "module Mutex\n  extend Lockable\nend\n"},
    }.each do |expected_kind, source|
      parsed = include_member_guard_parse(source, "native-selected-root-#{expected_kind}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)
      tree = parsed.tree.not_nil!
      mixin_node = tree.nodes.find { |node| node.kind.to_s == expected_kind }.not_nil!

      lowered = AdamasV2::ScalarLowerer.new(tree.revision).lower_roots(
        tree,
        [mixin_node.ref],
        mixin_node.span
      )
      lowered.success?.should be_false
      lowered.tree.should be_nil
      diagnostic = lowered.diagnostic.not_nil!
      diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::UnsupportedSyntax)
      diagnostic.range.should be_a(AdamasV2::SourceSpan)
      native_range = diagnostic.range.as(AdamasV2::SourceSpan)
      native_range.start_byte.should eq(mixin_node.span.start_byte)
      native_range.end_byte.should eq(mixin_node.span.end_byte)
    end
  end
end
