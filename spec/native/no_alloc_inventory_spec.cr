require "../spec_helper"
require "../support/native_instance_bridge"

# Test-only access permits corrupting a sealed fact to exercise the validator.
class AdamasV2::ProjectFunctionCandidate
  def replace_signature_fact_for_spec(fact : AdamasV2::ProjectFunctionSignatureFact?)
    @signature_fact = fact
  end
end

private def with_no_alloc_inventory(source : String, &)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("no-alloc-inventory") do |project|
    root = File.join(project, "main.adm")
    File.write(root, source)
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "no-alloc-inventory", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1, max_dependency_depth: 1,
        max_file_bytes: 8192_i64, max_aggregate_bytes: 8192_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    snapshot = session.run(root_path: root)
    snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
    budget = AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 1, max_nodes: 1024_i64, max_require_edges: 1_i64, max_events: 128_i64,
      max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
    )
    origins = AdamasV2::ProjectSourceOrigins.seal(snapshot, budget).as(AdamasV2::ProjectSourceOriginsSealed).origins
    yield origins, AdamasV2::ProjectFunctionInventory.build(origins)
  end
end

private def with_no_alloc_fact(
  fact : AdamasV2::ProjectFunctionSignatureFact,
  marker_ref : AdamasV2::ProjectSourceRef?,
  marker_span : AdamasV2::SourceSpan?,
  ordered_refs : Array(AdamasV2::ProjectSourceRef)? = nil,
  raise_ref : AdamasV2::ProjectSourceRef? = fact.no_raise_restriction_ref,
  raise_span : AdamasV2::SourceSpan? = fact.no_raise_restriction_span,
) : AdamasV2::ProjectFunctionSignatureFact
  AdamasV2::ProjectFunctionSignatureFact.new(
    fact.syntax_ref, fact.span, ordered_refs || fact.ordered_child_refs, fact.ordered_child_spans, fact.parameters,
    fact.result_type_ref, fact.result_type_span, fact.result_scalar_type,
    fact.failure_restriction_ref, fact.failure_restriction_span, fact.failure_type_ref,
    fact.failure_type_span, fact.failure_scalar_type, marker_ref, marker_span, fact.supported_shape, raise_ref, raise_span,
  )
end

describe "no alloc signature custody" do
  it "retains exact ordered children on ordinary, fallible, and exported callables" do
    source = <<-ADM
      def plain(x : Int32) : Int32
        x
      end
      def bounded(x : Int32) : Int32 no alloc
        x
      end
      def checked(x : Int32) : Int32 fails Int32 no alloc
        fail => x
      end
      fun exported(x : Int32) : Int32 no alloc
        x
      end
      ADM
    with_no_alloc_inventory(source) do |origins, inventory|
      inventory.candidates.map(&.name).should eq(["plain", "bounded", "checked", "exported"])
      inventory.candidates.map(&.no_alloc?).should eq([false, true, true, true])
      inventory.candidates.map(&.fallible?).should eq([false, false, true, false])
      inventory.candidates.each do |candidate|
        fact = candidate.signature_fact.not_nil!
        signature = origins.resolve(fact.syntax_ref).node
        refs = fact.ordered_child_refs
        spans = fact.ordered_child_spans
        refs.map(&.node_ref).should eq(signature.children)
        refs.size.should eq(2 + (candidate.fallible? ? 1 : 0) + (candidate.no_alloc? ? 1 : 0))
        refs.each_with_index do |ref, index|
          node = origins.resolve(ref).node
          node.span.start_byte.should eq(spans[index].start_byte)
          node.span.end_byte.should eq(spans[index].end_byte)
        end
        if candidate.no_alloc?
          marker = origins.resolve(fact.no_alloc_restriction_ref.not_nil!).node
          marker.kind.no_alloc_restriction?.should be_true
          marker.children.should be_empty
          marker.ref.should eq(signature.children.last)
          span = candidate.no_alloc_span.not_nil!
          String.new(candidate.origin.revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq("no alloc")
        else
          candidate.no_alloc_span.should be_nil
        end
        if candidate.fallible?
          origins.resolve(fact.failure_restriction_ref.not_nil!).node.ref.should eq(signature.children[-2])
        end
      end
      export = AdamasV2::ProjectScalarExport.capture(origins, inventory, AdamasV2::ScalarCompileBudget.new).not_nil!
      export.name.should eq("exported")
      inventory.resolve(export.reference).no_alloc?.should be_true
    end
  end

  it "rejects omitted and substituted source restrictions at publication" do
    source = <<-ADM
      def other(x : Int32) : Int32 no alloc
        x
      end
      fun exported(x : Int32) : Int32 no alloc
        x
      end
      ADM
    with_no_alloc_inventory(source) do |origins, inventory|
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
      program = lowered.program.not_nil!
      candidate = inventory.candidates_named("exported").first
      fact = candidate.signature_fact.not_nil!
      sibling = inventory.candidates_named("other").first
      other = sibling.signature_fact.not_nil!
      begin
        sibling.replace_signature_fact_for_spec(with_no_alloc_fact(other, nil, nil))
        bodies = program.reachable_bodies
        bodies.delete(sibling.reference)
        expect_raises(ArgumentError, "no alloc obligation differs from the source signature") do
          AdamasV2::ProjectScalarProgramValidator.validate!(
            origins, inventory, origins.root_origin, program.main, program.root_statement_refs,
            bodies, AdamasV2::ScalarCompileBudget.new, export: program.export)
        end
      ensure
        sibling.replace_signature_fact_for_spec(other)
      end
      refs = fact.ordered_child_refs
      original = refs.last
      copied_revision = AdamasV2::SourceRevision.capture(original.unit_key, candidate.origin.revision.bytes)
      refs[-1] = AdamasV2::ProjectSourceRef.new(original.owner, original.unit_key, copied_revision, original.arena_id, original.node_ref)
      forged = [
        with_no_alloc_fact(fact, nil, nil),
        with_no_alloc_fact(fact, other.no_alloc_restriction_ref, other.no_alloc_restriction_span),
        with_no_alloc_fact(fact, fact.no_alloc_restriction_ref, fact.result_type_span),
        with_no_alloc_fact(fact, nil, fact.no_alloc_restriction_span),
        with_no_alloc_fact(fact, fact.no_alloc_restriction_ref, fact.no_alloc_restriction_span, refs),
      ]
      begin
        forged.each do |replacement|
          candidate.replace_signature_fact_for_spec(replacement)
          expect_raises(ArgumentError) do
            AdamasV2::ProjectScalarProgramValidator.validate!(
              origins, inventory, origins.root_origin, program.main, program.root_statement_refs,
              program.reachable_bodies, AdamasV2::ScalarCompileBudget.new, export: program.export)
          end
        end
      ensure
        candidate.replace_signature_fact_for_spec(fact)
      end
    end
  end
end

describe "no raise signature custody" do
  it "refuses unchecked single-unit and general instance paths before discarding an unused promise" do
    with_no_alloc_inventory("def unused(x : Int32) : Int32 no raise\n  unknown(x)\nend\n0") do |origins, _|
      origin = origins.root_origin
      result = AdamasV2::ScalarProgramLowerer.new(origin.revision, origin.tree).lower
      result.diagnostic.not_nil!.code.no_raise_unproven?.should be_true
      budget = AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 1, max_nodes: 1024_i64, max_require_edges: 1_i64, max_events: 128_i64,
        max_unit_depth: 1, max_ast_depth: 64, max_total_source_bytes: 8192_i64,
      )
      rejected = AdamasV2::ProjectNativeInstanceInventory.build(origins, budget)
      rejected.as(AdamasV2::ProjectNativeInstanceInventoryRejected).code.should eq("NoRaiseUnproven")
    end
  end

  it "keeps each source obligation even when an unused function has all three clauses" do
    source = <<-ADM
      def other(x : Int32) : Int32 no raise
        x
      end
      def unused(x : Int32) : Int32 fails Int32 no alloc no raise
        fail => x
      end
      fun exported(x : Int32) : Int32 no alloc no raise
        x
      end
      ADM
    with_no_alloc_inventory(source) do |origins, inventory|
      inventory.no_raise_count.should eq(3)
      inventory.no_alloc_count.should eq(2)
      lowered = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower
      lowered.success?.should be_true, lowered.unavailable.try(&.diagnostic.message)
      program = lowered.program.not_nil!
      candidate = inventory.candidates_named("unused").first
      fact = candidate.signature_fact.not_nil!
      other = inventory.candidates_named("other").first.signature_fact.not_nil!
      markers = fact.ordered_child_refs.last(3).map { |ref| origins.resolve(ref).node.kind }
      markers.should eq([AdamasV2::SyntaxNodeKind::FailureRestriction, AdamasV2::SyntaxNodeKind::NoAllocRestriction,
                         AdamasV2::SyntaxNodeKind::NoRaiseRestriction])
      alloc = fact.no_alloc_restriction_ref
      alloc_span = fact.no_alloc_restriction_span
      swapped = fact.ordered_child_refs
      swapped.swap(-1, -2)
      forged = [
        with_no_alloc_fact(fact, alloc, alloc_span, raise_ref: nil, raise_span: nil),
        with_no_alloc_fact(fact, alloc, alloc_span, raise_ref: nil),
        with_no_alloc_fact(fact, alloc, alloc_span, raise_ref: other.no_raise_restriction_ref, raise_span: other.no_raise_restriction_span),
        with_no_alloc_fact(fact, alloc, alloc_span, raise_span: alloc_span),
        with_no_alloc_fact(fact, alloc, alloc_span, swapped),
        with_no_alloc_fact(fact, nil, nil),
      ]
      begin
        forged.each do |replacement|
          candidate.replace_signature_fact_for_spec(replacement)
          expect_raises(ArgumentError) do
            AdamasV2::ProjectScalarProgramValidator.validate!(
              origins, inventory, origins.root_origin, program.main, program.root_statement_refs,
              program.reachable_bodies, AdamasV2::ScalarCompileBudget.new, export: program.export)
          end
        end
      ensure
        candidate.replace_signature_fact_for_spec(fact)
      end
      unused = inventory.candidates_named("other").first
      bodies = program.reachable_bodies
      bodies.delete(unused.reference).should_not be_nil
      expect_raises(ArgumentError, "reachable function has no published body record") do
        AdamasV2::ProjectScalarProgramValidator.validate!(
          origins, inventory, origins.root_origin, program.main, program.root_statement_refs,
          bodies, AdamasV2::ScalarCompileBudget.new, export: program.export)
      end
    end
  end
end
