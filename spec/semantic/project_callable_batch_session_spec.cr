require "spec"
require "random/secure"
require "../../src/adamas_v2"

private class ProjectCallableBatchSessionSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-callable-batch-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive callable batch fixture directory") unless @owned
  end

  def write(source : String) : Nil
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_files << "root.cr" unless @created_files.includes?("root.cr")
    File.write(File.join(@root, "root.cr"), source)
  end

  def path : String
    File.expand_path("root.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned callable batch fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned callable batch fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def callable_batch_capture(
  workspace : ProjectCallableBatchSessionSpecWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-callable-batch-session-spec",
    resolution_root_id: "project-callable-batch-session-spec-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 4,
    max_require_edges: 4_i64,
    max_dependency_depth: 2,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 4_000, max_ast_depth: 128)
  )
  parsed = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.path)
  parsed.parses.values.each do |result|
    result.status.should eq(AdamasV2::ParseStatus::Complete)
  end
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)
  parsed
end

private def callable_batch_snapshot(parsed : AdamasV2::ParsedSourceSnapshot) : AdamasV2::ProjectHirSourceSnapshot
  budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 4,
    max_nodes: 4_000_i64,
    max_require_edges: 4_i64,
    max_events: 4_000_i64,
    max_unit_depth: 2,
    max_ast_depth: 128,
    max_total_source_bytes: 32_768_i64
  )
  captured = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, budget)
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  captured.as(AdamasV2::ProjectHirSourceSnapshot)
end

private def callable_batch_site(
  index : AdamasV2::ProjectCallableIndex,
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  name : String,
) : AdamasV2::ProjectDeclarationCallSite
  index.inventory.call_sites.find do |site|
    site.scope.declaration_scope? && site.name == name
  end.not_nil!
end

private def callable_batch_operator_site(
  index : AdamasV2::ProjectCallableIndex,
  snapshot : AdamasV2::ProjectHirSourceSnapshot,
  operator : String,
  scope : AdamasV2::ProjectDeclarationCallSiteScope = AdamasV2::ProjectDeclarationCallSiteScope::DeclarationScope,
) : AdamasV2::ProjectDeclarationCallSite
  index.inventory.call_sites.find do |site|
    next false unless site.scope == scope && site.call_form.try(&.operator?)
    snapshot.resolve(site.call).name == operator
  end.not_nil!
end

private def callable_batch_blockers(
  reconciliation : AdamasV2::ProjectCallableBatchReconciliation,
) : Array(AdamasV2::ProjectNominalNodeRef)
  reconciliation.should be_a(AdamasV2::ProjectCallableBatchBlocked)
  reconciliation.as(AdamasV2::ProjectCallableBatchBlocked).blockers.map(&.source_ref)
end

describe "ProjectCallableBatchSession reconciliation" do
  it "reconciles each hook only after its exact selection or primitive disposition" do
    workspace = ProjectCallableBatchSessionSpecWorkspace.new
    begin
      workspace.write(<<-CR)
        class Ops
          def self.pick(value : ::Int32) : ::Int32
            value
          end
        end
        Ops.pick(41)
        1 + 2
        after_hook()
        CR
      parsed = callable_batch_capture(workspace)
      snapshot = callable_batch_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      session = AdamasV2::ProjectCallableBatchSession.new(index)
      pick = callable_batch_site(index, snapshot, "pick")
      plus = callable_batch_operator_site(index, snapshot, "+")
      after = callable_batch_site(index, snapshot, "after_hook")

      session.select(pick, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupFound
      )
      callable_batch_blockers(session.finish).should contain(plus.invocation.source_ref)
      callable_batch_blockers(session.finish).should contain(after.invocation.source_ref)

      recorded = session.record_primitive(
        plus,
        plus.call_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      )
      recorded.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRecorded)

      blockers = callable_batch_blockers(session.finish)
      blockers.should eq([after.invocation.source_ref])
    ensure
      workspace.remove
    end
  end

  it "accepts exact direct +, *, and > witnesses with their declared result types" do
    workspace = ProjectCallableBatchSessionSpecWorkspace.new
    begin
      workspace.write("1 + 2\n3 * 4\n5 > 1\n")
      parsed = callable_batch_capture(workspace)
      snapshot = callable_batch_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      session = AdamasV2::ProjectCallableBatchSession.new(index)

      {
        {"+", AdamasV2::ProjectCallableScalarType::Int32},
        {"*", AdamasV2::ProjectCallableScalarType::Int32},
        {">", AdamasV2::ProjectCallableScalarType::Bool},
      }.each do |operator, expected_result|
        site = callable_batch_operator_site(index, snapshot, operator)
        children = site.call_children
        children.size.should eq(2)
        recorded = session.record_primitive(
          site,
          children,
          [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
          expected_result
        )
        recorded.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRecorded)
        disposition = recorded.as(AdamasV2::ProjectCallableBatchPrimitiveRecorded).disposition
        disposition.call_site.same?(site).should be_true
        disposition.operand_refs.map(&.source_ref).should eq(children.map(&.source_ref))
        disposition.operand_types.should eq([
          AdamasV2::ProjectCallableScalarType::Int32,
          AdamasV2::ProjectCallableScalarType::Int32,
        ])
        disposition.result_type.should eq(expected_result)
      end

      reconciliation = session.finish
      reconciliation.should be_a(AdamasV2::ProjectCallableBatchReconciled)
      positive = reconciliation.as(AdamasV2::ProjectCallableBatchReconciled)
      positive.primitive_dispositions.size.should eq(3)
      positive.raw_coverage_state.should eq(AdamasV2::ProjectDeclarationCoverageState::Partial)
    ensure
      workspace.remove
    end
  end

  it "blocks wrong primitive children, types, results, and unsupported operators" do
    workspace = ProjectCallableBatchSessionSpecWorkspace.new
    begin
      workspace.write("1 + 2\n3 * 4\n5 > 1\n9 - 2\n10 / 2\n11 % 3\n")
      parsed = callable_batch_capture(workspace)
      snapshot = callable_batch_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      session = AdamasV2::ProjectCallableBatchSession.new(index)
      plus = callable_batch_operator_site(index, snapshot, "+")
      multiply = callable_batch_operator_site(index, snapshot, "*")
      greater = callable_batch_operator_site(index, snapshot, ">")
      minus = callable_batch_operator_site(index, snapshot, "-")
      division = callable_batch_operator_site(index, snapshot, "/")
      modulo = callable_batch_operator_site(index, snapshot, "%")

      plus_children = plus.call_children
      session.record_primitive(
        plus,
        plus_children.reverse,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      session.record_primitive(
        plus,
        plus_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRecorded)

      multiply_children = multiply.call_children
      session.record_primitive(
        multiply,
        multiply_children,
        [AdamasV2::ProjectCallableScalarType::Bool, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      session.record_primitive(
        multiply,
        multiply_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRecorded)

      greater_children = greater.call_children
      session.record_primitive(
        greater,
        greater_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      session.record_primitive(
        greater,
        greater_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Bool
      ).should be_a(AdamasV2::ProjectCallableBatchPrimitiveRecorded)

      unsupported_sites = [minus, division, modulo]
      unsupported_sites.each do |site|
        children = site.call_children
        children.size.should eq(2)
        rejected = session.record_primitive(
          site,
          children,
          [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
          AdamasV2::ProjectCallableScalarType::Int32
        )
        rejected.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
        rejected.as(AdamasV2::ProjectCallableBatchPrimitiveRejected).reason.should eq(
          AdamasV2::ProjectCallableBatchUnknownReason::UnsupportedPrimitiveSite
        )
      end
      callable_batch_blockers(session.finish).should eq(unsupported_sites.map { |site| site.invocation.source_ref })
    ensure
      workspace.remove
    end
  end

  it "makes repeated demands idempotent and blocks conflicts at body and operator sites" do
    workspace = ProjectCallableBatchSessionSpecWorkspace.new
    begin
      workspace.write(<<-CR)
        def increment(value : ::Int32) : ::Int32
          value
        end
        class Inner
          def self.run(value : ::Int32) : ::Int32
            increment(value) + 1
          end
        end
        Inner.run(41)
        CR
      parsed = callable_batch_capture(workspace)
      snapshot = callable_batch_snapshot(parsed)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(snapshot)
      session = AdamasV2::ProjectCallableBatchSession.new(index)
      body_call = index.inventory.call_sites.find do |site|
        site.scope == AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan && site.name == "increment"
      end.not_nil!
      first = session.select(body_call, [AdamasV2::ProjectCallableScalarType::Int32])
      first.should be_a(AdamasV2::ProjectCallableLookupFound)
      repeated = session.select(body_call, [AdamasV2::ProjectCallableScalarType::Int32])
      repeated.should be_a(AdamasV2::ProjectCallableLookupFound)
      session.selection_for(body_call).not_nil!.result.should eq(first)
      session.select(body_call, [AdamasV2::ProjectCallableScalarType::Bool]).should be_a(
        AdamasV2::ProjectCallableLookupUnknown
      )

      plus = callable_batch_operator_site(
        index,
        snapshot,
        "+",
        AdamasV2::ProjectDeclarationCallSiteScope::NonDeclarationScan
      )
      session.select(
        plus,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32]
      ).should be_a(AdamasV2::ProjectCallableLookupUnknown)
      conflicting_primitive = session.record_primitive(
        plus,
        plus.call_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      )
      conflicting_primitive.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      blockers = callable_batch_blockers(session.finish)
      blockers.should contain(body_call.invocation.source_ref)
      blockers.should contain(plus.invocation.source_ref)
    ensure
      workspace.remove
    end
  end

  it "rejects foreign and recaptured sites for selection and primitive recording" do
    workspace = ProjectCallableBatchSessionSpecWorkspace.new
    foreign_workspace = ProjectCallableBatchSessionSpecWorkspace.new
    begin
      source = "1 + 2\n"
      workspace.write(source)
      foreign_workspace.write(source)

      first_parsed = callable_batch_capture(workspace)
      first_snapshot = callable_batch_snapshot(first_parsed)
      first_index = AdamasV2::ProjectCallableIndex.from_snapshot(first_snapshot)
      first_session = AdamasV2::ProjectCallableBatchSession.new(first_index)
      first_plus = callable_batch_operator_site(first_index, first_snapshot, "+")

      foreign_parsed = callable_batch_capture(foreign_workspace)
      foreign_snapshot = callable_batch_snapshot(foreign_parsed)
      foreign_index = AdamasV2::ProjectCallableIndex.from_snapshot(foreign_snapshot)
      foreign_session = AdamasV2::ProjectCallableBatchSession.new(foreign_index)
      foreign_plus = callable_batch_operator_site(foreign_index, foreign_snapshot, "+")

      first_session.select(foreign_plus, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupInvalidReference
      )
      rejected_foreign = first_session.record_primitive(
        foreign_plus,
        foreign_plus.call_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      )
      rejected_foreign.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      rejected_foreign.as(AdamasV2::ProjectCallableBatchPrimitiveRejected).reason.should eq(
        AdamasV2::ProjectCallableBatchUnknownReason::ForeignOrStaleCallSite
      )

      recaptured_parsed = callable_batch_capture(workspace)
      recaptured_snapshot = callable_batch_snapshot(recaptured_parsed)
      recaptured_index = AdamasV2::ProjectCallableIndex.from_snapshot(recaptured_snapshot)
      recaptured_session = AdamasV2::ProjectCallableBatchSession.new(recaptured_index)
      recaptured_session.select(first_plus, [AdamasV2::ProjectCallableScalarType::Int32]).should be_a(
        AdamasV2::ProjectCallableLookupInvalidReference
      )
      stale_primitive = recaptured_session.record_primitive(
        first_plus,
        first_plus.call_children,
        [AdamasV2::ProjectCallableScalarType::Int32, AdamasV2::ProjectCallableScalarType::Int32],
        AdamasV2::ProjectCallableScalarType::Int32
      )
      stale_primitive.should be_a(AdamasV2::ProjectCallableBatchPrimitiveRejected)
      stale_primitive.as(AdamasV2::ProjectCallableBatchPrimitiveRejected).reason.should eq(
        AdamasV2::ProjectCallableBatchUnknownReason::ForeignOrStaleCallSite
      )
    ensure
      workspace.remove
      foreign_workspace.remove
    end
  end
end
