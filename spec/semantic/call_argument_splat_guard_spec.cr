require "spec"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types"
require "../../src/adamas_v2/semantic/project_hir/project_hir_type_unifier"

private class CallArgumentSplatGuardWorkspace
  getter root : String
  @owned : Bool = false

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-call-argument-splat-guard-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive call-argument splat fixture directory") unless @owned
  end

  def write(source : String) : Nil
    File.write(path, source)
  end

  def path : String
    raise ArgumentError.new("fixture workspace is not owned") unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
    File.expand_path("root.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned call-argument splat fixture directory changed identity")
    end
    fixture = File.join(@root, "root.cr")
    raise IO::Error.new("owned call-argument splat fixture changed identity") if File.symlink?(fixture)
    File.delete(fixture) if File.file?(fixture)
    Dir.delete(@root)
    @owned = false
  end
end

private def call_argument_splat_guard_capture(
  workspace : CallArgumentSplatGuardWorkspace,
) : Tuple(AdamasV2::ProjectHirSourceSnapshot, AdamasV2::ProjectCallableIndex)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "call-argument-splat-guard-spec",
    resolution_root_id: "call-argument-splat-guard-spec-root"
  )
  parsed = AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
    budget: AdamasV2::CompileSessionBudget.new(
      max_units: 2,
      max_require_edges: 2_i64,
      max_dependency_depth: 1,
      max_file_bytes: 32_768_i64,
      max_aggregate_bytes: 65_536_i64,
      parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 8_000, max_ast_depth: 128)
    )
  ).run(root_path: workspace.path)
  parsed.parses.values.each do |result|
    result.status.should eq(AdamasV2::ParseStatus::Complete)
  end
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.diagnostic_count.should eq(0)

  captured = AdamasV2::ProjectHirSourceSnapshot.capture(
    parsed,
    AdamasV2::ProjectNominalIndexBudget.new(
      max_units: 2,
      max_nodes: 8_000_i64,
      max_require_edges: 2_i64,
      max_events: 8_000_i64,
      max_unit_depth: 1,
      max_ast_depth: 128,
      max_total_source_bytes: 65_536_i64
    )
  )
  captured.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  sources = captured.as(AdamasV2::ProjectHirSourceSnapshot)
  {sources, AdamasV2::ProjectCallableIndex.from_snapshot(sources)}
end

private def call_argument_splat_guard_site(
  index : AdamasV2::ProjectCallableIndex,
  source : String,
  fragment : String,
) : AdamasV2::ProjectDeclarationCallSite
  start_byte = source.index(fragment).not_nil!.to_i64
  index.inventory.call_sites.find { |site| site.call_span.start_byte == start_byte }.not_nil!
end

private def call_argument_splat_guard_int32 : AdamasV2::ProjectCallableScalarType
  AdamasV2::ProjectCallableScalarType::Int32
end

private def call_argument_splat_guard_hir_int32 : AdamasV2::ProjectHirTypeKey
  AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
end

describe "call-argument splat semantic lookup guards" do
  it "does not bind a splat wrapper to one caller-supplied scalar type" do
    source = <<-CR
      def pick(value : ::Int32) : ::Int32
        value
      end

      def identity(value : T) : T forall T
        value
      end

      pick(1_i32)
      pick(*1_i32)
      identity(1_i32)
      identity(*1_i32)
      CR
    workspace = CallArgumentSplatGuardWorkspace.new
    begin
      workspace.write(source)
      sources, index = call_argument_splat_guard_capture(workspace)

      pick_control = call_argument_splat_guard_site(index, source, "pick(1_i32)")
      pick_splat = call_argument_splat_guard_site(index, source, "pick(*1_i32)")
      pick_control_result = index.lookup_for_batch(pick_control, [call_argument_splat_guard_int32])
      pick_control_result.should be_a(AdamasV2::ProjectCallableLookupFound)
      pick_splat_node = sources.resolve(pick_splat.call)
      pick_splat_node.children.size.should eq(1)
      sources.tree_for(pick_splat.call.source_ref.unit_key)
        .resolve(pick_splat_node.children.first).kind.call_argument_splat?.should be_true
      pick_splat_result = index.lookup_for_batch(pick_splat, [call_argument_splat_guard_int32])
      pick_splat_result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      pick_splat_result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedCallShape
      )

      identity_control = call_argument_splat_guard_site(index, source, "identity(1_i32)")
      identity_splat = call_argument_splat_guard_site(index, source, "identity(*1_i32)")
      template = AdamasV2::ProjectCallableCandidateCatalog.from_index(index).templates.find do |candidate|
        candidate.event.name == "identity" && !candidate.event.callable_forall_list.nil?
      end.not_nil!
      identity_control_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
        index,
        identity_control,
        template,
        [call_argument_splat_guard_hir_int32],
        sources
      )
      identity_control_result.should be_a(AdamasV2::ProjectHirFormalApplicable)

      identity_splat_node = sources.resolve(identity_splat.call)
      identity_splat_node.children.size.should eq(1)
      sources.tree_for(identity_splat.call.source_ref.unit_key)
        .resolve(identity_splat_node.children.first).kind.call_argument_splat?.should be_true
      identity_splat_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
        index,
        identity_splat,
        template,
        [call_argument_splat_guard_hir_int32],
        sources
      )
      identity_splat_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      identity_splat_result.as(AdamasV2::ProjectHirFormalApplicabilityUnknown).reason.should eq(
        AdamasV2::ProjectHirFormalUnknownReason::UnsupportedBindingForm
      )
    ensure
      workspace.remove
    end
  end

  it "refuses splats before legacy receiver-call resolution while preserving the scalar control" do
    control_source = <<-CR
      class Ops
        def self.pick(value : ::Int32) : ::Int32
          value
        end
      end
      Ops.pick(1_i32)
      CR
    splat_source = <<-CR
      class Ops
        def self.pick(value : ::Int32) : ::Int32
          value
        end
      end
      Ops.pick(*1_i32)
      CR
    control_workspace = CallArgumentSplatGuardWorkspace.new
    splat_workspace = CallArgumentSplatGuardWorkspace.new
    begin
      control_workspace.write(control_source)
      splat_workspace.write(splat_source)
      _, control_index = call_argument_splat_guard_capture(control_workspace)
      control_site = call_argument_splat_guard_site(control_index, control_source, "Ops.pick(1_i32)")
      control_result = control_index.lookup(control_site.call, [call_argument_splat_guard_int32])
      control_result.should be_a(AdamasV2::ProjectCallableLookupFound)

      splat_sources, splat_index = call_argument_splat_guard_capture(splat_workspace)
      splat_site = call_argument_splat_guard_site(splat_index, splat_source, "Ops.pick(*1_i32)")
      splat_node = splat_sources.resolve(splat_site.call)
      splat_node.children.size.should eq(2)
      splat_sources.tree_for(splat_site.call.source_ref.unit_key)
        .resolve(splat_node.children.last).kind.call_argument_splat?.should be_true
      splat_result = splat_index.lookup(splat_site.call, [call_argument_splat_guard_int32])
      splat_result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      splat_result.as(AdamasV2::ProjectCallableLookupUnknown).reason.should eq(
        AdamasV2::ProjectCallableUnknownReason::UnsupportedCallShape
      )
    ensure
      control_workspace.remove
      splat_workspace.remove
    end
  end
end
