# Behavioral assertions exercise the builder and immutable snapshot API. The
# inventory, resolver, replay, compatibility, and query helpers stay private;
# implementation ownership and dependency seams are reviewed from the source
# graph rather than encoded as brittle type-name assertions.
require "../spec_helper"

private def nominal_index_parse(source : String, uri : String = "mem://nominal-index")
  unit = AdamasV2::SourceUnitKey.new("nominal-index-spec", uri, "unit-scope")
  revision = AdamasV2::SourceRevision.capture(unit, source.to_slice)
  AdamasV2::Parser.new(revision).parse
end

private def nominal_fixture(name : String) : String
  File.read("#{__DIR__}/fixtures/#{name}")
end

private def nominal_decl_refs(
  tree : AdamasV2::SyntaxTree,
  kind : AdamasV2::SyntaxNodeKind,
  segments : Array(String),
  absolute : Bool = false,
  expected_struct : Bool? = nil,
) : Array(AdamasV2::NodeRef)
  tree.nodes.compact_map do |node|
    next unless node.kind == kind
    unless expected_struct.nil?
      next unless node.kind.class_def? && node.is_struct == expected_struct.not_nil!
    end

    name_path = tree.resolve(node.children.first)
    next unless name_path.kind.path? && name_path.path_is_absolute == absolute
    actual = name_path.children.map { |ref| tree.resolve(ref).name.not_nil! }
    node.ref if actual == segments
  end
end

private def nominal_super_path(tree : AdamasV2::SyntaxTree, declaration_ref : AdamasV2::NodeRef) : AdamasV2::NodeRef?
  declaration = tree.resolve(declaration_ref)
  declaration.children.skip(1).each do |ref|
    child = tree.resolve(ref)
    return child.ref if child.kind.path?
  end
  nil
end

private def nominal_indexed(parse_result : AdamasV2::ParseResult)
  built = AdamasV2::NominalIndexBuilder.build(parse_result)
  built.should be_a(AdamasV2::NominalIndexIndexed)
  built.as(AdamasV2::NominalIndexIndexed)
end

describe "NominalIndexBuilder public behavioral contract" do
  it "keeps ClassVariable expressions and compound writes outside declaration inventory" do
    baseline = nominal_index_parse("class InventoryBoundaryProbe\nend\n", "mem://inventory-boundary-baseline")
    with_expressions = nominal_index_parse(
      "class InventoryBoundaryProbe\n  @@value = 1\n  @@value += 2\n  @@value\n  def truth : Bool\n    true && false\n  end\nend\n",
      "mem://inventory-boundary-class-variables"
    )
    baseline.status.should eq(AdamasV2::ParseStatus::Complete)
    with_expressions.status.should eq(AdamasV2::ParseStatus::Complete)

    baseline_tree = baseline.tree.not_nil!
    expression_tree = with_expressions.tree.not_nil!
    expression_tree.nodes.count { |node| node.kind.class_variable? }.should eq(3)
    expression_tree.nodes.count(&.kind.op_assign?).should eq(1)
    expression_tree.nodes.count(&.kind.and?).should eq(1)

    baseline_index = nominal_indexed(baseline).index
    expression_index = nominal_indexed(with_expressions).index
    baseline_index.captured_nominal_inventory_complete?.should be_true
    expression_index.captured_nominal_inventory_complete?.should be_true
    baseline_index.events.size.should eq(1)
    expression_index.events.size.should eq(1)
    baseline_owner = baseline_tree.resolve(baseline_tree.root)
    expression_owner = expression_tree.resolve(expression_tree.root)
    baseline_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    expression_owner.kind.should eq(AdamasV2::SyntaxNodeKind::ClassDef)
    baseline_slot = baseline_index.slot_for_declaration(baseline_owner.ref).not_nil!
    expression_slot = expression_index.slot_for_declaration(expression_owner.ref).not_nil!
    baseline_slot.name.should eq("InventoryBoundaryProbe")
    expression_slot.name.should eq(baseline_slot.name)
    baseline_slot.kind.should eq(AdamasV2::NominalKind::Class)
    expression_slot.kind.should eq(baseline_slot.kind)
  end

  it "keeps operator methods and their Self parameter inside the existing owner inventory" do
    parsed = nominal_index_parse(<<-CR, "mem://operator-method-owner-inventory")
      class OperatorMethodInventoryProbe
        def ==(other : self) : Bool
          true
        end
        def !=(other : Int32) : Bool
          false
        end
        def <(other : Int32) : Bool
          true
        end
        def <=(other : Int32) : Bool
          true
        end
        def >(other : Int32) : Bool
          false
        end
        def >=(other : Int32) : Bool
          false
        end
      end
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    owner = tree.nodes.find(&.kind.class_def?).not_nil!
    methods = tree.nodes.select(&.kind.method_def?)
    methods.size.should eq(6)
    tree.nodes.count(&.kind.method_parameter?).should eq(6)
    tree.nodes.count(&.kind.self_type?).should eq(1)

    index = nominal_indexed(parsed).index
    index.captured_nominal_inventory_complete?.should be_true
    index.events.size.should eq(1)
    index.events.first.source_node_ref.should eq(owner.ref)
    index.slot_for_declaration(owner.ref).should_not be_nil
    methods.each { |method| index.slot_for_declaration(method.ref).should be_nil }
  end

  it "keeps receiver methods inside the explicit owner inventory without widening it" do
    parsed = nominal_index_parse(
      "class ReceiverMethodInventoryProbe\n  def self.issue : self\n  end\nend\n",
      "mem://receiver-method-inventory"
    )
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    owner_ref = nominal_decl_refs(
      tree,
      AdamasV2::SyntaxNodeKind::ClassDef,
      ["ReceiverMethodInventoryProbe"],
      expected_struct: false
    ).first
    method = tree.nodes.find(&.kind.method_def?).not_nil!
    index = nominal_indexed(parsed).index

    index.slot_for_declaration(owner_ref).should_not be_nil
    index.slot_for_declaration(method.ref).should be_nil
    events = index.events
    events.size.should eq(1)
    tree.resolve(events.first.source_node_ref).ref.should eq(owner_ref)
  end

  it "indexes all explicit reopenings in order and binds every contribution to one capture" do
    parsed = nominal_index_parse(nominal_fixture("nominal_index_closed_inventory.cr"))
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    complete = nominal_indexed(parsed)
    index = complete.index

    # This flag means captured-unit syntax inventory only, not complete
    # Crystal lookup, project inclusion closure, or semantic-parent closure.
    index.captured_nominal_inventory_complete?.should be_true

    reopened_modules = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["NominalIndexClosedInventoryProbe"])
    reopened_modules.size.should eq(2)
    first = index.slot_for_declaration(reopened_modules[0]).not_nil!
    second = index.slot_for_declaration(reopened_modules[1]).not_nil!
    first.id.should eq(second.id)
    first.contributions.size.should eq(2)
    first.contributions.map(&.event_ordinal).should eq(first.contributions.map(&.event_ordinal).sort)
    first.contributions.each do |contribution|
      contribution.source_revision_id.should eq(parsed.revision.id)
      contribution.node_ref.validate_for!(tree.arena_id, tree.nodes.size.to_i64)
      contribution.span.validate_for!(parsed.revision)
      tree.resolve(contribution.node_ref).kind.module_def?.should be_true
    end

    leaves = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Leaf"], expected_struct: false)
    leaves.size.should eq(2)
    index.slot_for_declaration(leaves[0]).not_nil!.id.should eq(index.slot_for_declaration(leaves[1]).not_nil!.id)
    index.slot_for_declaration(leaves[0]).not_nil!.contributions.size.should eq(2)

    reparsed = nominal_index_parse(nominal_fixture("nominal_index_closed_inventory.cr"))
    reparsed.revision.unit.should eq(parsed.revision.unit)
    reparsed.revision.id.should_not eq(parsed.revision.id)
    reparsed.tree.not_nil!.arena_id.should_not eq(tree.arena_id)
    expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
      reparsed.tree.not_nil!.resolve(first.contributions.first.node_ref)
    end
    reparsed_index = nominal_indexed(reparsed).index
    reparsed_index.snapshot_id.should_not eq(index.snapshot_id)
    reparsed_tree = reparsed.tree.not_nil!
    reparsed_module_ref = nominal_decl_refs(reparsed_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["NominalIndexClosedInventoryProbe"]).first
    foreign_namespace = reparsed_index.slot_for_declaration(reparsed_module_ref).not_nil!.namespace_ref
    local_path_ref = tree.resolve(reopened_modules.first).children.first
    foreign_namespace_query = index.query_nominal_path(
      local_path_ref, foreign_namespace, AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    foreign_namespace_query.as(AdamasV2::NominalPathError).code.should eq(AdamasV2::NominalPathErrorCode::ForeignNamespaceHandle)

    foreign_path_ref = reparsed_tree.resolve(reparsed_module_ref).children.first
    foreign_path_query = index.query_nominal_path(
      foreign_path_ref, first.namespace_ref, AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    foreign_path_query.as(AdamasV2::NominalPathError).code.should eq(AdamasV2::NominalPathErrorCode::ForeignPathReference)

    events = index.events
    events.clear
    index.events.size.should be > 0
    contributions = first.contributions
    contributions.clear
    first.contributions.size.should eq(2)
  end

  it "reserves the resolved parent/name slot, independently of kind and spelling" do
    parsed = nominal_index_parse(nominal_fixture("relative_vs_absolute_namespace_parent.cr"))
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    tree = parsed.tree.not_nil!
    index = nominal_indexed(parsed).index

    root_class = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["QualifiedRootChoiceProbe", "SharedLeaf"], expected_struct: false).first
    local_struct = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["QualifiedRootChoiceProbe", "SharedLeaf"], expected_struct: true).first
    absolute_class = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ClassDef, ["QualifiedRootChoiceProbe", "SharedLeaf"], absolute: true, expected_struct: false).first
    index.slot_for_declaration(root_class).should be_nil
    index.slot_for_declaration(local_struct).should be_nil
    index.slot_for_declaration(absolute_class).should be_nil

    # A missing prefix is not synthesized from a single-unit miss: it may
    # resolve to an ambient builtin or another captured unit. Its conservative
    # footprint keeps same-spelled prefixes unresolved in other namespaces.
    index.events.count(&.unresolved_parent?).should be >= 2

    # A root-only relative prefix inside a module owner resolves locally in the
    # pin. Module ownership avoids using an incomplete class ancestor chain as
    # evidence that an absent prefix is closed.
    prefix_parse = nominal_index_parse(nominal_fixture("relative_prefix_root_only.cr"))
    prefix_tree = prefix_parse.tree.not_nil!
    prefix_index = nominal_indexed(prefix_parse).index
    root_leaf = nominal_decl_refs(prefix_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Leaf"], expected_struct: false).first
    owner_leaf = nominal_decl_refs(prefix_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["RelativeRootOnlyPrefixProbe", "Leaf"], expected_struct: true).first
    root_leaf_slot = prefix_index.slot_for_declaration(root_leaf).not_nil!
    prefix_index.slot_for_declaration(owner_leaf).should be_nil
    root_leaf_slot.kind.should eq(AdamasV2::NominalKind::Class)

    # Once the parent is explicit in the captured unit, relative and absolute
    # qualified paths resolve to distinct lexical namespace slots.
    controls = nominal_index_parse(<<-CR, "mem://captured-parent-controls")
      module CapturedParentControl
      end
      module CapturedParentOwner
        module CapturedParentControl
        end
        class CapturedParentControl::RootLeaf
        end
        class ::CapturedParentControl::AbsoluteLeaf
        end
      end
      CR
    controls.status.should eq(AdamasV2::ParseStatus::Complete)
    control_tree = controls.tree.not_nil!
    control_index = nominal_indexed(controls).index
    root_leaf = nominal_decl_refs(control_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["CapturedParentControl", "RootLeaf"]).first
    absolute_leaf = nominal_decl_refs(control_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["CapturedParentControl", "AbsoluteLeaf"], absolute: true).first
    root_control_slot = control_index.slot_for_declaration(root_leaf).not_nil!
    absolute_control_slot = control_index.slot_for_declaration(absolute_leaf).not_nil!
    captured_parents = nominal_decl_refs(control_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["CapturedParentControl"])
    captured_parents.size.should eq(2)
    root_parent = control_index.slot_for_declaration(captured_parents.first).not_nil!
    nested_parent = control_index.slot_for_declaration(captured_parents.last).not_nil!
    root_control_slot.parent_slot_id.should eq(nested_parent.id)
    absolute_control_slot.parent_slot_id.should eq(root_parent.id)
    root_control_slot.parent_slot_id.should_not eq(absolute_control_slot.parent_slot_id)
  end

  it "applies directional generic-header compatibility to the existing slot" do
    {
      {"generic_reopen_direction_class.cr", AdamasV2::SyntaxNodeKind::ClassDef, "GenericClassForwardProbe"},
      {"generic_reopen_direction_module.cr", AdamasV2::SyntaxNodeKind::ModuleDef, "GenericModuleForwardProbe"},
    }.each do |fixture, kind, name|
      parsed = nominal_index_parse(nominal_fixture(fixture), "mem://#{name}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      refs = nominal_decl_refs(parsed.tree.not_nil!, kind, [name])
      refs.size.should eq(2)
      index = nominal_indexed(parsed).index
      slot = index.slot_for_declaration(refs.first).not_nil!
      slot.id.should eq(index.slot_for_declaration(refs.last).not_nil!.id)
      slot.contributions.size.should eq(2)
      slot.generic_header.not_nil!.type_parameter_names.should eq(["T"])
    end

    {
      {"generic_reopen_reverse_class.cr", AdamasV2::SyntaxNodeKind::ClassDef, "PlainClassReverseProbe"},
      {"generic_reopen_reverse_module.cr", AdamasV2::SyntaxNodeKind::ModuleDef, "PlainModuleReverseProbe"},
    }.each do |fixture, kind, name|
      parsed = nominal_index_parse(nominal_fixture(fixture), "mem://#{fixture}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = parsed.tree.not_nil!
      refs = nominal_decl_refs(tree, kind, [name])
      refs.size.should eq(2)
      index = nominal_indexed(parsed).index
      first = index.slot_for_declaration(refs.first).not_nil!
      later = index.slot_for_declaration(refs.last).not_nil!
      first.id.should eq(later.id)
      later.generic_header.not_nil!.type_parameter_names.should eq(["T"])
      event = index.events.find { |candidate| candidate.source_node_ref == refs.last }.not_nil!
      event.state.should eq(AdamasV2::NominalEventState::CompatibilityUnknown)
      event.footprints.map(&.reason).should contain(AdamasV2::NominalUnknownReason::GenericHeaderCompatibilityNotClosed)
      query = index.query_nominal_path(
        tree.resolve(refs.last).children.first,
        index.root_namespace_ref,
        AdamasV2::NominalLookupMode::ExactDirectNamespace
      )
      query.should be_a(AdamasV2::NominalPathUnknown)
      query.as(AdamasV2::NominalPathUnknown).event_node_refs.should contain(refs.last)
    end

    mismatch = nominal_index_parse(nominal_fixture("nominal_generic_shape_mismatch.cr"), "mem://generic-shape-mismatch")
    mismatch.status.should eq(AdamasV2::ParseStatus::Complete)
    mismatch_result = AdamasV2::NominalIndexBuilder.build(mismatch)
    mismatch_result.should be_a(AdamasV2::NominalIndexRejected)
    mismatch_result.as(AdamasV2::NominalIndexRejected).diagnostics.first.code.should eq(AdamasV2::NominalRegistrationError::GenericHeaderConflict)

    headerless_then_two_headers = nominal_index_parse(<<-CR, "mem://headerless-generic-then-conflict")
      class HeaderlessThenGenericConflictProbe
      end
      class HeaderlessThenGenericConflictProbe(T)
      end
      class HeaderlessThenGenericConflictProbe(U)
      end
      CR
    headerless_then_two_headers.status.should eq(AdamasV2::ParseStatus::Complete)
    conflict_result = AdamasV2::NominalIndexBuilder.build(headerless_then_two_headers)
    conflict_result.should be_a(AdamasV2::NominalIndexRejected)
    conflict_result.as(AdamasV2::NominalIndexRejected).diagnostics.first.code.should eq(AdamasV2::NominalRegistrationError::GenericHeaderConflict)
  end

  it "preserves an unknown ambient generic header baseline" do
    {
      {"class Array\nend\nclass Array(T)\nend\n", AdamasV2::SyntaxNodeKind::ClassDef, "Array"},
      {"module Indexable\nend\nmodule Indexable(T)\nend\n", AdamasV2::SyntaxNodeKind::ModuleDef, "Indexable"},
    }.each_with_index do |(source, kind, name), ordinal|
      parsed = nominal_index_parse(source, "mem://ambient-generic-#{ordinal}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      tree = parsed.tree.not_nil!
      refs = nominal_decl_refs(tree, kind, [name])
      refs.size.should eq(2)
      index = nominal_indexed(parsed).index
      first = index.slot_for_declaration(refs.first).not_nil!
      later = index.slot_for_declaration(refs.last).not_nil!
      first.id.should eq(later.id)
      later.generic_header.not_nil!.type_parameter_names.should eq(["T"])
      event = index.events.find { |candidate| candidate.source_node_ref == refs.last }.not_nil!
      event.state.should eq(AdamasV2::NominalEventState::CompatibilityUnknown)
      event.footprints.map(&.reason).should contain(AdamasV2::NominalUnknownReason::GenericHeaderCompatibilityNotClosed)
      query = index.query_nominal_path(
        tree.resolve(refs.last).children.first,
        index.root_namespace_ref,
        AdamasV2::NominalLookupMode::ExactDirectNamespace
      )
      query.should be_a(AdamasV2::NominalPathUnknown)
      unknown = query.as(AdamasV2::NominalPathUnknown)
      unknown.event_node_refs.should contain(refs.last)
      unknown.observed_candidates.map(&.id).should contain(later.id)
    end
  end

  it "reports class/struct and enum/class incompatibility against one slot" do
    class_struct = nominal_index_parse(nominal_fixture("nominal_class_struct_conflict.cr"), "mem://kind-conflict")
    class_struct.status.should eq(AdamasV2::ParseStatus::Complete)
    kind_rejection = AdamasV2::NominalIndexBuilder.build(class_struct)
    kind_rejection.should be_a(AdamasV2::NominalIndexRejected)
    kind_rejection.as(AdamasV2::NominalIndexRejected).diagnostics.first.code.should eq(AdamasV2::NominalRegistrationError::KindConflict)

    [
      "enum NominalEnumClassSharedSlotProbe\n  Member\nend\nclass NominalEnumClassSharedSlotProbe\nend\n",
      "class NominalEnumClassSharedSlotProbe\nend\nenum NominalEnumClassSharedSlotProbe\n  Member\nend\n",
    ].each_with_index do |source, ordinal|
      parsed = nominal_index_parse(source, "mem://enum-class-conflict-#{ordinal}")
      parsed.status.should eq(AdamasV2::ParseStatus::Complete)
      built = AdamasV2::NominalIndexBuilder.build(parsed)
      built.should be_a(AdamasV2::NominalIndexRejected)
      built.as(AdamasV2::NominalIndexRejected).diagnostics.first.code.should eq(AdamasV2::NominalRegistrationError::KindConflict)
    end
  end

  it "retains unresolved registrations and continues indexing disjoint later declarations" do
    source = <<-CR
      class OwnerWithImplicitParents
        def read_parent(receiver : Object)
          receiver.@parent_slot_id
        end
        class UnknownPrefix::Leaf
          class Descendant
          end
        end
      end
      module KnownNamespace
        class Leaf
        end
        class Descendant
        end
        class Query < DefinitelyDisjointName
        end
      end
      CR
    parsed = nominal_index_parse(source, "mem://unresolved-parent")
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)
    complete = nominal_indexed(parsed)
    index = complete.index
    index.captured_nominal_inventory_complete?.should be_true

    tree = parsed.tree.not_nil!
    method = tree.nodes.find { |node| node.kind.method_def? && node.name == "read_parent" }.not_nil!
    read = tree.nodes.find(&.kind.read_instance_var?).not_nil!
    read.name.should eq("@parent_slot_id")
    declaration_refs = tree.nodes.select do |node|
      node.kind.class_def? || node.kind.module_def? || node.kind.enum_def?
    end.sort_by(&.span.start_byte).map(&.ref)
    index.events.map(&.source_node_ref).should eq(declaration_refs)
    index.events.map(&.event_ordinal).should eq((0...declaration_refs.size).to_a)
    index.slot_for_declaration(method.ref).should be_nil
    index.slot_for_declaration(read.ref).should be_nil

    unresolved = index.events.find(&.unresolved_parent?).not_nil!
    unresolved.path_segment_refs.each { |ref| ref.validate_for!(parsed.tree.not_nil!.arena_id, parsed.tree.not_nil!.nodes.size.to_i64) }
    known_namespace_ref = nominal_decl_refs(parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::ModuleDef, ["KnownNamespace"]).first
    known_namespace = index.slot_for_declaration(known_namespace_ref).not_nil!
    known_leaf_ref = nominal_decl_refs(parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::ClassDef, ["Leaf"], expected_struct: false).first
    known_descendant_ref = nominal_decl_refs(parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::ClassDef, ["Descendant"], expected_struct: false).last
    known_leaf = index.slot_for_declaration(known_leaf_ref).not_nil!
    known_descendant = index.slot_for_declaration(known_descendant_ref).not_nil!
    known_leaf.kind.should eq(AdamasV2::NominalKind::Class)
    known_descendant.kind.should eq(AdamasV2::NominalKind::Class)

    unresolved.path_segment_refs.size.should eq(2)
    unresolved_query = index.query_nominal_path(
      parsed.tree.not_nil!.resolve(known_leaf_ref).children.first,
      known_namespace.namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    unresolved_query.should be_a(AdamasV2::NominalPathUnknown)
    unresolved_unknown = unresolved_query.as(AdamasV2::NominalPathUnknown)
    unresolved_unknown.reasons.any?(&.unresolved_registration?).should be_true
    unresolved_unknown.event_node_refs.should contain(unresolved.source_node_ref)
    reasons_copy = unresolved_unknown.reasons
    reasons_copy.clear
    unresolved_unknown.reasons.any?(&.unresolved_registration?).should be_true
    refs_copy = unresolved_unknown.event_node_refs
    refs_copy.clear
    unresolved_unknown.event_node_refs.should contain(unresolved.source_node_ref)

    descendant_query = index.query_nominal_path(
      parsed.tree.not_nil!.resolve(known_descendant_ref).children.first,
      known_namespace.namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    descendant_query.should be_a(AdamasV2::NominalPathUnknown)
    descendant_query.as(AdamasV2::NominalPathUnknown).reasons.any?(&.unresolved_registration?).should be_true

    query_ref = nominal_decl_refs(parsed.tree.not_nil!, AdamasV2::SyntaxNodeKind::ClassDef, ["Query"], expected_struct: false).first
    disjoint_path = nominal_super_path(parsed.tree.not_nil!, query_ref).not_nil!
    disjoint_query = index.query_nominal_path(
      disjoint_path,
      known_namespace.namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    disjoint_query.should be_a(AdamasV2::NominalPathAbsentWithinCapturedUnit)
    absent_names = disjoint_query.as(AdamasV2::NominalPathAbsentWithinCapturedUnit).queried_names
    absent_names.clear
    disjoint_query.as(AdamasV2::NominalPathAbsentWithinCapturedUnit).queried_names.should eq(["DefinitelyDisjointName"])
    index.namespace_closure(known_namespace.namespace_ref).should be_a(AdamasV2::NominalScopeOpen)
  end

  it "keeps ambient prefixes and visibility parents unresolved before kind checks" do
    ambient = nominal_index_parse(<<-CR, "mem://ambient-object-prefix")
      class Object::NominalPrefixAmbientProbe
      end
      class Object
      end
      CR
    ambient.status.should eq(AdamasV2::ParseStatus::Complete)
    ambient_tree = ambient.tree.not_nil!
    ambient_index = nominal_indexed(ambient).index
    qualified_ref = nominal_decl_refs(
      ambient_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Object", "NominalPrefixAmbientProbe"]
    ).first
    object_ref = nominal_decl_refs(ambient_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Object"]).first
    ambient_index.slot_for_declaration(qualified_ref).should be_nil
    ambient_index.slot_for_declaration(object_ref).not_nil!.kind.should eq(AdamasV2::NominalKind::Class)
    ambient_event = ambient_index.events.find { |event| event.source_node_ref == qualified_ref }.not_nil!
    ambient_event.unresolved_parent?.should be_true
    object_query = ambient_index.query_nominal_path(
      ambient_tree.resolve(qualified_ref).children.first,
      ambient_index.root_namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    object_query.should be_a(AdamasV2::NominalPathUnknown)
    object_unknown = object_query.as(AdamasV2::NominalPathUnknown)
    object_unknown.reasons.should contain(AdamasV2::NominalUnknownReason::PrefixMayResolveOutsideCapturedUnit)
    object_unknown.event_node_refs.should contain(qualified_ref)

    private_source = <<-CR
      private class PrivateNamespaceRootProbe
        class PrivateNamespaceDescendantProbe
        end
      end
      struct PrivateNamespaceRootProbe
      end
      CR
    private_parse = nominal_index_parse(private_source, "mem://private-namespace-parent")
    private_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    private_tree = private_parse.tree.not_nil!
    private_index = nominal_indexed(private_parse).index
    hidden_root_ref = nominal_decl_refs(
      private_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["PrivateNamespaceRootProbe"], expected_struct: false
    ).first
    hidden_descendant_ref = nominal_decl_refs(
      private_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["PrivateNamespaceDescendantProbe"], expected_struct: false
    ).first
    visible_struct_ref = nominal_decl_refs(
      private_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["PrivateNamespaceRootProbe"], expected_struct: true
    ).first
    private_index.slot_for_declaration(hidden_root_ref).should be_nil
    private_index.slot_for_declaration(hidden_descendant_ref).should be_nil
    visible_struct = private_index.slot_for_declaration(visible_struct_ref).not_nil!
    visible_struct.kind.should eq(AdamasV2::NominalKind::Struct)

    private_root_query = private_index.query_nominal_path(
      private_tree.resolve(hidden_root_ref).children.first,
      private_index.root_namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    private_root_query.should be_a(AdamasV2::NominalPathUnknown)
    private_root_unknown = private_root_query.as(AdamasV2::NominalPathUnknown)
    private_root_unknown.reasons.should contain(AdamasV2::NominalUnknownReason::VisibilitySemanticsNotModeled)
    private_root_unknown.event_node_refs.should contain(hidden_root_ref)

    descendant_query = private_index.query_nominal_path(
      private_tree.resolve(hidden_descendant_ref).children.first,
      private_index.root_namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    descendant_query.should be_a(AdamasV2::NominalPathUnknown)
    descendant_unknown = descendant_query.as(AdamasV2::NominalPathUnknown)
    descendant_unknown.reasons.should contain(AdamasV2::NominalUnknownReason::UnresolvedRegistration)
    descendant_unknown.event_node_refs.should contain(hidden_descendant_ref)
  end

  it "keeps captured-unit absence separate from project-visible type lookup" do
    closed_source = "module QueryOwner\n class Query < MissingNominal\n end\nend\n"
    closed_parse = nominal_index_parse(closed_source, "mem://closure-probe")
    closed_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    closed_tree = closed_parse.tree.not_nil!
    closed_index = nominal_indexed(closed_parse).index
    query_ref = nominal_decl_refs(closed_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Query"], expected_struct: false).first
    missing_path = nominal_super_path(closed_tree, query_ref).not_nil!
    query_owner_ref = nominal_decl_refs(closed_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["QueryOwner"]).first
    query_owner = closed_index.slot_for_declaration(query_owner_ref).not_nil!
    unit_query = closed_index.query_nominal_path(missing_path, query_owner.namespace_ref, AdamasV2::NominalLookupMode::ExactDirectNamespace)
    unit_query.should be_a(AdamasV2::NominalPathAbsentWithinCapturedUnit)
    query_class_namespace = closed_index.slot_for_declaration(query_ref).not_nil!.namespace_ref
    type_query = closed_index.query_nominal_path(missing_path, query_class_namespace, AdamasV2::NominalLookupMode::TypeContext)
    type_query.should be_a(AdamasV2::NominalPathUnknown)
    type_unknown = type_query.as(AdamasV2::NominalPathUnknown)
    type_unknown.reasons.should contain(AdamasV2::NominalUnknownReason::OrdinaryTypeLookupNotImplemented)
    type_unknown.reasons.should contain(AdamasV2::NominalUnknownReason::ImplicitSemanticParentLookup)
    type_unknown.event_node_refs.should contain(query_ref)

    open_source = <<-CR
      class OwnerWithImplicitParents
        class UnknownPrefix::Leaf
          class Descendant
          end
        end
      end
      module KnownNamespace
      end
      CR
    open_parse = nominal_index_parse(open_source, "mem://type-context-known-closure")
    open_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    open_tree = open_parse.tree.not_nil!
    open_index = nominal_indexed(open_parse).index
    known_namespace_ref = nominal_decl_refs(open_tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["KnownNamespace"]).first
    leaf_ref = nominal_decl_refs(open_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["UnknownPrefix", "Leaf"], expected_struct: false).first
    leaf_path_ref = open_tree.resolve(leaf_ref).children.first
    type_with_unresolved = open_index.query_nominal_path(
      leaf_path_ref,
      open_index.slot_for_declaration(known_namespace_ref).not_nil!.namespace_ref,
      AdamasV2::NominalLookupMode::TypeContext
    ).as(AdamasV2::NominalPathUnknown)
    type_with_unresolved.reasons.should contain(AdamasV2::NominalUnknownReason::UnresolvedRegistration)
    type_with_unresolved.event_node_refs.should_not be_empty

    open_parse = nominal_index_parse("require \"external\"\n" + closed_source, "mem://closure-probe")
    open_parse.status.should eq(AdamasV2::ParseStatus::Complete)
    open_tree = open_parse.tree.not_nil!
    open_index = nominal_indexed(open_parse).index
    open_query_ref = nominal_decl_refs(open_tree, AdamasV2::SyntaxNodeKind::ClassDef, ["Query"], expected_struct: false).first
    open_path_ref = nominal_super_path(open_tree, open_query_ref).not_nil!
    open_owner = open_index.slot_for_declaration(open_query_ref).not_nil!
    open_query = open_index.query_nominal_path(open_path_ref, open_owner.namespace_ref, AdamasV2::NominalLookupMode::TypeContext)
    open_query.should be_a(AdamasV2::NominalPathUnknown)
    open_query.as(AdamasV2::NominalPathUnknown).reasons.should contain(AdamasV2::NominalUnknownReason::RequiredUnitNotCaptured)
    open_query.as(AdamasV2::NominalPathUnknown).event_node_refs.should contain(open_index.require_refs.first)
    open_index.require_refs.first.validate_for!(open_tree.arena_id, open_tree.nodes.size.to_i64)
    exposed_require_refs = open_index.require_refs
    exposed_require_refs.clear
    open_index.require_refs.size.should eq(1)
    open_index.snapshot_id.should_not eq(closed_index.snapshot_id)
  end

  it "does not fabricate an empty index when parsing exposes no tree" do
    source = "class Box\n  @@count = 0\n\n  private def bump\n    @@count += 1\n  end\nend\n"
    parsed = nominal_index_parse(source, "mem://nominal-index-visibility-free-method-write-no-tree")
    parsed.status.should eq(AdamasV2::ParseStatus::Unsupported)
    parsed.tree.should be_nil
    parsed.root.should be_nil
    issue = parsed.issue.not_nil!
    issue.code.should eq(AdamasV2::ParseIssueCode::UnsupportedSyntax)
    issue.message.should eq("ClassVariable OpAssign is only admitted at a method statement or local-assignment RHS entry")
    expected = "+="
    expected_start = source.index(expected).not_nil!.to_i64
    issue_range = issue.range.as(AdamasV2::SourceSpan)
    issue_range.validate_for!(parsed.revision)
    issue_range.start_byte.should eq(expected_start)
    issue_range.end_byte.should eq(expected_start + expected.bytesize)
    String.new(parsed.revision.bytes[issue_range.start_byte.to_i...issue_range.end_byte.to_i]).should eq(expected)
    rejected = nominal_index_parse("module MissingEnd\n", "mem://rejected")
    rejected.status.should eq(AdamasV2::ParseStatus::Rejected)
    budget_revision = AdamasV2::SourceRevision.capture(
      AdamasV2::SourceUnitKey.new("nominal-index-spec", "mem://budget", "unit-scope"),
      "module Budgeted\nend\n".to_slice
    )
    budgeted = AdamasV2::Parser.new(budget_revision, AdamasV2::ParseBudget.new(max_nodes: 1)).parse
    budgeted.status.should eq(AdamasV2::ParseStatus::BudgetExceeded)

    [parsed, rejected, budgeted].each do |no_tree|
      no_tree.tree.should be_nil
      unavailable = AdamasV2::NominalIndexBuilder.build(no_tree)
      unavailable.should be_a(AdamasV2::NominalIndexUnavailable)
      unavailable.as(AdamasV2::NominalIndexUnavailable).index.should be_nil
      unavailable.as(AdamasV2::NominalIndexUnavailable).parse_status.should eq(no_tree.status)
    end
  end

  it "retains nominal declarations when an explicit if/else appears in a method" do
    parsed = nominal_index_parse(
      "module Outer\n def unsupported_here\n  if true\n   1\n  else\n   2\n  end\n end\nend\n",
      "mem://nominal-explicit-if-else"
    )
    parsed.status.should eq(AdamasV2::ParseStatus::Complete), parsed.issue.try(&.message)

    tree = parsed.tree.not_nil!
    control = tree.nodes.find(&.kind.if?).not_nil!
    condition, then_body, else_body = control.children.map { |ref| tree.resolve(ref) }
    condition.kind.should eq(AdamasV2::SyntaxNodeKind::BoolLiteral)
    then_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)
    else_body.kind.should eq(AdamasV2::SyntaxNodeKind::NumberLiteral)

    outer_ref = nominal_decl_refs(tree, AdamasV2::SyntaxNodeKind::ModuleDef, ["Outer"]).first
    index = nominal_indexed(parsed).index
    index.captured_nominal_inventory_complete?.should be_true
    index.events.size.should eq(1)
    index.events.first.source_node_ref.should eq(outer_ref)
    outer_slot = index.slot_for_declaration(outer_ref).not_nil!
    outer_slot.name.should eq("Outer")
    outer_slot.kind.should eq(AdamasV2::NominalKind::Module)
  end

  it "keeps call-attached block syntax outside ordered nominal contributions" do
    parsed = nominal_index_parse(<<-CR, "mem://call-block-nominal-inventory")
      class CallBlockNominalInventoryProbe
        def run
          result = @@mutex.synchronize do
            1
          end
        end
      end
      class CallBlockNominalInventoryProbe(T)
      end
      CR
    parsed.status.should eq(AdamasV2::ParseStatus::Complete)

    tree = parsed.tree.not_nil!
    class_refs = nominal_decl_refs(
      tree,
      AdamasV2::SyntaxNodeKind::ClassDef,
      ["CallBlockNominalInventoryProbe"],
      expected_struct: false
    )
    class_refs.size.should eq(2)

    method_ref = tree.nodes.find(&.kind.method_def?).not_nil!.ref
    call_with_block_ref = tree.nodes.find(&.kind.call_with_block?).not_nil!.ref
    block_ref = tree.nodes.find(&.kind.block?).not_nil!.ref
    call_ref = tree.nodes.find { |node| node.kind.call? && node.name == "synchronize" }.not_nil!.ref

    index = nominal_indexed(parsed).index
    index.captured_nominal_inventory_complete?.should be_true
    index.events.map(&.source_node_ref).should eq(class_refs)
    index.events.size.should eq(2)
    [method_ref, call_with_block_ref, block_ref, call_ref].each do |non_declaration_ref|
      index.slot_for_declaration(non_declaration_ref).should be_nil
    end

    first_slot = index.slot_for_declaration(class_refs.first).not_nil!
    reopened_slot = index.slot_for_declaration(class_refs.last).not_nil!
    first_slot.kind.should eq(AdamasV2::NominalKind::Class)
    reopened_slot.id.should eq(first_slot.id)
    contributions = reopened_slot.contributions
    contributions.map(&.node_ref).should eq(class_refs)
    contributions.map(&.event_ordinal).should eq([0, 1])

    second_path = tree.resolve(class_refs.last).children.first
    compatibility = index.query_nominal_path(
      second_path,
      index.root_namespace_ref,
      AdamasV2::NominalLookupMode::ExactDirectNamespace
    )
    compatibility.should be_a(AdamasV2::NominalPathUnknown)
    compatibility.as(AdamasV2::NominalPathUnknown).reasons.should contain(
      AdamasV2::NominalUnknownReason::GenericHeaderCompatibilityNotClosed
    )
    compatibility.as(AdamasV2::NominalPathUnknown).event_node_refs.should contain(class_refs.last)
  end
end
