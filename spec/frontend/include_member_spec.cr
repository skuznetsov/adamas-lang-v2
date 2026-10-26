require "../spec_helper"

private def include_member_parse(source : String) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("include-member-spec", "mem://include-member/root", "root"),
    source.to_slice
  )
  AdamasV2::Parser.new(revision).parse
end

private def include_member_source_text(source : String, span : AdamasV2::SourceSpan) : String
  source.byte_slice(span.start_byte.to_i32, (span.end_byte - span.start_byte).to_i32)
end

private def include_member_path_text(tree : AdamasV2::SyntaxTree, ref : AdamasV2::NodeRef) : String
  path = tree.resolve(ref)
  prefix = path.path_is_absolute ? "::" : ""
  prefix + path.children.map { |segment_ref| tree.resolve(segment_ref).name.not_nil! }.join("::")
end

private def include_member_assert_one(
  source : String,
  target_text : String,
  absolute : Bool,
  expected_owner_kind : String,
) : Nil
  result = include_member_parse(source)
  result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
  tree = result.tree.not_nil!
  includes = tree.nodes.select { |node| node.kind.to_s == "Include" }
  includes.size.should eq(1)
  include_node = includes.first
  include_node.children.size.should eq(1)
  target = tree.resolve(include_node.children.first)
  target.kind.path?.should be_true
  target.path_is_absolute.should eq(absolute)
  include_member_path_text(tree, target.ref).should eq(target_text)
  include_member_source_text(source, include_node.span).should eq("include #{target_text}")
  include_member_source_text(source, target.span).should eq(target_text)

  body = tree.nodes.find do |node|
    node.kind.nominal_body? && node.children.includes?(include_node.ref)
  end.not_nil!
  owner = tree.nodes.find do |node|
    (node.kind.class_def? || node.kind.module_def?) && node.children.last? == body.ref
  end.not_nil!
  owner.kind.to_s.should eq(expected_owner_kind)
end

describe "direct nominal Include member" do
  it "parses the nested Sync::Mutex include with one direct Path target" do
    source = "module Sync\n  class Mutex\n    include Lockable\n  end\nend\n"
    result = include_member_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)
    result.issue.should be_nil

    tree = result.tree.not_nil!
    include_node = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
    include_node.children.size.should eq(1)
    target = tree.resolve(include_node.children.first)
    target.kind.path?.should be_true
    include_member_source_text(source, include_node.span).should eq("include Lockable")
    include_member_source_text(source, target.span).should eq("Lockable")

    mutex_body = tree.nodes.find do |node|
      node.kind.nominal_body? && node.children.includes?(include_node.ref)
    end.not_nil!
    mutex = tree.nodes.find do |node|
      node.kind.class_def? && node.children.last? == mutex_body.ref
    end.not_nil!
    include_member_path_text(tree, mutex.children.first).should eq("Mutex")

    sync_body = tree.nodes.find do |node|
      node.kind.nominal_body? && node.children.includes?(mutex.ref)
    end.not_nil!
    sync = tree.nodes.find do |node|
      node.kind.module_def? && node.children.last? == sync_body.ref
    end.not_nil!
    include_member_path_text(tree, sync.children.first).should eq("Sync")
  end

  it "preserves the existing simple, qualified, and absolute Path forms across nominal owners" do
    include_member_assert_one(
      "class Cell\n  include Lockable\nend\n",
      "Lockable",
      false,
      "ClassDef"
    )
    include_member_assert_one(
      "module Sync\n  include Runtime::Lockable\nend\n",
      "Runtime::Lockable",
      false,
      "ModuleDef"
    )
    include_member_assert_one(
      "struct LockState\n  include ::Sync::Lockable\nend\n",
      "::Sync::Lockable",
      true,
      "ClassDef"
    )
    include_member_assert_one(
      "module Sync\n  abstract class Mutex(T) < Base\n    include Lockable\n  end\nend\n",
      "Lockable",
      false,
      "ClassDef"
    )
  end

  it "keeps repeated includes ordered around existing methods and fields" do
    source = "class Cell\n  include First\n  def read : Int32\n    1\n  end\n  @value : Int32\n  include Runtime::Second\nend\n"
    result = include_member_parse(source)
    result.status.should eq(AdamasV2::ParseStatus::Complete), result.issue.try(&.message)

    tree = result.tree.not_nil!
    body = tree.nodes.find do |node|
      node.kind.nominal_body? && node.children.any? { |child| tree.resolve(child).kind.to_s == "Include" }
    end.not_nil!
    body.children.map { |child| tree.resolve(child).kind.to_s }.should eq(
      ["Include", "MethodDef", "TypeDeclaration", "Include"]
    )
    include_nodes = body.children.map { |child| tree.resolve(child) }.select { |node| node.kind.to_s == "Include" }
    include_nodes.map { |node| include_member_path_text(tree, node.children.first) }.should eq(
      ["First", "Runtime::Second"]
    )
  end

  it "accepts a same-line separator and a CRLF body with a trailing target comment" do
    {
      {"same-line", "class Cell; include Lockable; end\n"},
      {"crlf-comment", "class Cell\r\n  include Lockable # retained comment\r\nend\r\n"},
    }.each do |label, source|
      result = include_member_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), label
      tree = result.tree.not_nil!
      include_node = tree.nodes.find { |node| node.kind.to_s == "Include" }.not_nil!
      include_member_source_text(source, include_node.span).should eq("include Lockable")
      include_member_path_text(tree, include_node.children.first).should eq("Lockable")
    end
  end

  it "admits Extend directives as nominal members with source-owned roots" do
    {
      {"self", "module M\n  extend self\nend\n", "self"},
      {"module path", "module M\n  extend Helpers\nend\n", "Helpers"},
    }.each do |label, source, target_text|
      result = include_member_parse(source)
      result.status.should eq(AdamasV2::ParseStatus::Complete), "#{label}: #{result.issue.try(&.message)}"
      tree = result.tree.not_nil!
      extends = tree.nodes.select { |node| node.kind.to_s == "Extend" }
      extends.size.should eq(1), label
      extend_node = extends.first
      include_member_source_text(source, extend_node.span).should eq("extend #{target_text}")
      extend_node.children.size.should eq(1)
      target = tree.resolve(extend_node.children.first)
      include_member_source_text(source, target.span).should eq(target_text)
      body = tree.nodes.find do |node|
        node.kind.nominal_body? && node.children.includes?(extend_node.ref)
      end.not_nil!
      owner = tree.nodes.find do |node|
        node.kind.module_def? && node.children.last? == body.ref
      end.not_nil!
      owner.kind.to_s.should eq("ModuleDef")
    end
  end
end
