require "../spec_helper"
require "json"

private def source_span_inventory_fixture : JSON::Any
  JSON.parse(File.read("#{__DIR__}/../frontend/fixtures/parser_source_span.json"))
end

describe "SourceSpan nominal inventory boundary" do
  it "retains explicit declarations while keeping type-context lookup unknown" do
    fixture = source_span_inventory_fixture
    source = fixture["source"].as_s
    revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("source-span-inventory", "mem://source-span/inventory", "root"),
      source.to_slice
    )
    parsed = AdamasV2::Parser.new(revision).parse
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!

    declarations = tree.nodes.select do |node|
      node.kind.module_def? || node.kind.class_def? || node.kind.enum_def?
    end
    declarations.size.should eq(2)
    declarations.count(&.kind.module_def?).should eq(1)
    declarations.count(&.kind.class_def?).should eq(1)
    declarations.count(&.kind.enum_def?).should eq(0)

    indexed = AdamasV2::NominalIndexBuilder.build(parsed).as(AdamasV2::NominalIndexIndexed).index
    indexed.captured_nominal_inventory_complete?.should be_true
    indexed.events.size.should eq(2)
    declarations.each do |declaration|
      indexed.slot_for_declaration(declaration.ref).should_not be_nil
    end

    class_declaration = declarations.find(&.kind.class_def?).not_nil!
    class_namespace = indexed.slot_for_declaration(class_declaration.ref).not_nil!.namespace_ref
    type_declaration = tree.nodes.find do |node|
      next false unless node.kind.type_declaration?

      target = tree.resolve(node.children.first)
      target.kind.instance_variable? && target.name == "@revision_id"
    end.not_nil!
    indexed.slot_for_declaration(type_declaration.ref).should be_nil
    type_path = tree.resolve(type_declaration.children.last)
    type_path.kind.path?.should be_true
    type_path.children.map { |segment| tree.resolve(segment).name }.should eq(["SourceRevisionId"])
    type_query = indexed.query_nominal_path(
      type_path.ref,
      class_namespace,
      AdamasV2::NominalLookupMode::TypeContext
    ).as(AdamasV2::NominalPathUnknown)
    type_query.reasons.should contain(AdamasV2::NominalUnknownReason::OrdinaryTypeLookupNotImplemented)

    getter_call = tree.nodes.find { |node| node.kind.call? && node.name == "getter" }.not_nil!
    indexed.slot_for_declaration(getter_call.ref).should be_nil
  end
end
