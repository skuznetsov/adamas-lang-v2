require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/semantic/project_hir/project_hir_typed_call_types"
require "../../src/adamas_v2/semantic/project_hir/project_hir_type_unifier"

private class ProjectHirTypeUnifierSpecWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-hir-type-unifier-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive HIR type-unifier fixture directory") unless @owned
  end

  def write(source : String) : Nil
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("fixture workspace is not owned")
    end
    @created_files << "root.cr" unless @created_files.includes?("root.cr")
    File.write(File.join(@root, "root.cr"), source)
  end

  def path : String
    raise ArgumentError.new("fixture workspace is not owned") unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
    File.expand_path("root.cr", @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned HIR type-unifier fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned HIR type-unifier fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private def project_hir_type_unifier_capture(
  workspace : ProjectHirTypeUnifierSpecWorkspace,
) : Tuple(AdamasV2::ProjectHirSourceSnapshot, AdamasV2::ProjectCallableIndex, AdamasV2::ProjectCallableCandidateCatalog)
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-hir-type-unifier-spec",
    resolution_root_id: "project-hir-type-unifier-spec-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 2_i64,
    max_dependency_depth: 1,
    max_file_bytes: 32_768_i64,
    max_aggregate_bytes: 65_536_i64,
    parse_budget: AdamasV2::ParseBudget.new(max_nesting: 32, max_nodes: 8_000, max_ast_depth: 128)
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

  index_budget = AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 8_000_i64,
    max_require_edges: 2_i64,
    max_events: 8_000_i64,
    max_unit_depth: 1,
    max_ast_depth: 128,
    max_total_source_bytes: 65_536_i64
  )
  result = AdamasV2::ProjectHirSourceSnapshot.capture(parsed, index_budget)
  result.should be_a(AdamasV2::ProjectHirSourceSnapshot)
  sources = result.as(AdamasV2::ProjectHirSourceSnapshot)
  index = AdamasV2::ProjectCallableIndex.from_snapshot(sources)
  catalog = AdamasV2::ProjectCallableCandidateCatalog.from_index(index)
  {sources, index, catalog}
end

private def project_hir_type_unifier_template(
  catalog : AdamasV2::ProjectCallableCandidateCatalog,
  name : String,
  position : Int32 = 0,
) : AdamasV2::ProjectCallableCandidateTemplate
  catalog.templates.select { |template| template.event.name == name }[position]
end

private def project_hir_type_unifier_site_at(
  index : AdamasV2::ProjectCallableIndex,
  source : String,
  fragment : String,
) : AdamasV2::ProjectDeclarationCallSite
  start_byte = source.index(fragment).not_nil!.to_i64
  index.inventory.call_sites.find { |site| site.call_span.start_byte == start_byte }.not_nil!
end

private def project_hir_type_unifier_site_at_last(
  index : AdamasV2::ProjectCallableIndex,
  source : String,
  fragment : String,
) : AdamasV2::ProjectDeclarationCallSite
  start_byte = source.rindex(fragment).not_nil!.to_i64
  index.inventory.call_sites.find { |site| site.call_span.start_byte == start_byte }.not_nil!
end

private def project_hir_type_unifier_source : String
  <<-CR
    def repeated(left : T, right : T) : Bool forall T
      "body result deliberately differs from the declaration"
    end

    def ordered(left : T, right : U) : Bool forall T, U
      1_i32
    end

    def alpha(value : A) : Bool forall A
      false
    end

    def unbound(value : T) : T
      value
    end

    def qualified(value : Other::T) : Other::T forall T
      value
    end

    def rooted(value : ::T) : ::T forall T
      value
    end

    def concrete(value : ::Int32) : ::Bool
      value
    end

    def defaulted(value : T = 1_i32) : T forall T
      value
    end

    def overloaded(value : T) : T forall T
      value
    end

    overloaded(1_i32)

    def overloaded(value : ::Int32) : ::Bool
      false
    end

    class ReceiverOwner
      def self.echo(value : T) : T forall T
        value
      end
    end

    def body_caller : Bool
      repeated(1_i32, 2_i32)
      repeated(1_i32)
      repeated(1_i32, true)
      repeated(true, true)
      ordered(true, 1_i32)
      alpha(1_i32)
      unbound(1_i32)
      qualified(1_i32)
      rooted(1_i32)
      concrete(1_i32)
      defaulted()
      overloaded(1_i32)
      repeated(left: 1_i32, right: 2_i32)
      repeated(1_i32, 2_i32) do
        nil
      end
      ReceiverOwner.echo(1_i32)
    end

    def typed_function_caller() : ::Bool
      ordered(true, 1_i32)
    end

    # Formal applicability is candidate-local; declaration-scope hook coverage
    # remains attached to the issued call site for the demand layer to resolve.
    repeated(1_i32, 2_i32)
    CR
end

private class ProjectHirTypeUnifierSpecContext
  getter source : String
  getter workspace : ProjectHirTypeUnifierSpecWorkspace
  getter sources : AdamasV2::ProjectHirSourceSnapshot
  getter index : AdamasV2::ProjectCallableIndex
  getter catalog : AdamasV2::ProjectCallableCandidateCatalog

  def initialize
    @source = project_hir_type_unifier_source
    @workspace = ProjectHirTypeUnifierSpecWorkspace.new
    @workspace.write(@source)
    @sources, @index, @catalog = project_hir_type_unifier_capture(@workspace)
  end

  def candidate(name : String, forall : Bool? = nil) : AdamasV2::ProjectCallableCandidateTemplate
    candidate = @catalog.templates.find do |template|
      template.event.name == name && (forall.nil? || template.event.callable_forall_list.nil? == !forall.not_nil!)
    end
    candidate.not_nil!
  end

  def site(fragment : String) : AdamasV2::ProjectDeclarationCallSite
    project_hir_type_unifier_site_at(@index, @source, fragment)
  end

  def last_site(fragment : String) : AdamasV2::ProjectDeclarationCallSite
    project_hir_type_unifier_site_at_last(@index, @source, fragment)
  end

  def close : Nil
    @workspace.remove
  end
end

private def project_hir_type_unifier_int32 : AdamasV2::ProjectHirTypeKey
  AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Int32)
end

private def project_hir_type_unifier_bool : AdamasV2::ProjectHirTypeKey
  AdamasV2::ProjectHirPrimitiveTypeKey.new(AdamasV2::ProjectHirPrimitiveType::Bool)
end

private def with_project_hir_type_unifier_context(&block : ProjectHirTypeUnifierSpecContext ->)
  context = ProjectHirTypeUnifierSpecContext.new
  begin
    yield context
  ensure
    context.close
  end
end

describe AdamasV2::ProjectHirTypeUnifier do
  it "matches repeated and ordered method-owned forall variables without checking body or result" do
    with_project_hir_type_unifier_context do |context|
      repeated = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("repeated(1_i32, 2_i32)"),
        context.candidate("repeated"),
        [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
        context.sources
      )
      repeated.should be_a(AdamasV2::ProjectHirFormalApplicable)
      repeated_applicable = repeated.as(AdamasV2::ProjectHirFormalApplicable)
      repeated_applicable.type_bindings.size.should eq(1)
      repeated_binding = repeated_applicable.type_bindings.first
      repeated_binding.parameter.position.should eq(0)
      repeated_binding.argument.should eq(project_hir_type_unifier_int32)
      repeated_applicable.value_bindings.should be_empty
      repeated_applicable.formal_argument_mapping.should eq([
        AdamasV2::ProjectHirFormalArgumentMapping.new(0, 0),
        AdamasV2::ProjectHirFormalArgumentMapping.new(1, 1),
      ])

      ordered = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("ordered(true, 1_i32)"),
        context.candidate("ordered"),
        [project_hir_type_unifier_bool, project_hir_type_unifier_int32],
        context.sources
      )
      ordered.should be_a(AdamasV2::ProjectHirFormalApplicable)
      ordered_bindings = ordered.as(AdamasV2::ProjectHirFormalApplicable).type_bindings
      ordered_bindings.map(&.parameter.position).should eq([0, 1])
      ordered_bindings.map(&.argument).should eq([project_hir_type_unifier_bool, project_hir_type_unifier_int32])

      body_call = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("ordered(true, 1_i32)"),
        context.candidate("ordered"),
        [project_hir_type_unifier_bool, project_hir_type_unifier_int32],
        context.sources
      )
      body_call.should be_a(AdamasV2::ProjectHirFormalApplicable)
      body_call.as(AdamasV2::ProjectHirFormalApplicable).call_site.enclosing_callable.should_not be_nil

      typed_function_site = context.last_site("ordered(true, 1_i32)")
      typed_function_owner = context.sources.resolve(typed_function_site.enclosing_callable.not_nil!)
      typed_function_owner.kind.function_def?.should be_true
      typed_function_event = context.index.inventory.events.find do |event|
        event.declaration.source_ref == typed_function_site.enclosing_callable.not_nil!.source_ref
      end.not_nil!
      typed_function_event.declaration_kind.function?.should be_true
      typed_function_body_ref = typed_function_owner.children.last.not_nil!
      context.sources.tree_for(typed_function_site.enclosing_callable.not_nil!.source_ref.unit_key)
        .resolve(typed_function_body_ref).kind.function_body?.should be_true
      typed_function_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        typed_function_site,
        context.candidate("ordered"),
        [project_hir_type_unifier_bool, project_hir_type_unifier_int32],
        context.sources
      )
      typed_function_result.should be_a(AdamasV2::ProjectHirFormalApplicable)
      typed_function_result.as(AdamasV2::ProjectHirFormalApplicable).call_site.enclosing_callable.should_not be_nil

      top_level_site = context.last_site("repeated(1_i32, 2_i32)")
      top_level = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        top_level_site,
        context.candidate("repeated"),
        [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
        context.sources
      )
      top_level.should be_a(AdamasV2::ProjectHirFormalApplicable)
      top_level_applicable = top_level.as(AdamasV2::ProjectHirFormalApplicable)
      top_level_applicable.call_site.same?(top_level_site).should be_true
      top_level_applicable.call_site.hook_barrier.should_not be_nil
      top_level_applicable.call_site.hook_barrier_reason.not_nil!.unexpanded_hook?.should be_true
    end
  end

  it "returns NotApplicable only for supported arity and repeated-variable conflicts" do
    with_project_hir_type_unifier_context do |context|
      arity = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("repeated(1_i32)"),
        context.candidate("repeated"),
        [project_hir_type_unifier_int32],
        context.sources
      )
      arity.should be_a(AdamasV2::ProjectHirFormalNotApplicable)
      arity.as(AdamasV2::ProjectHirFormalNotApplicable).reason.should eq(
        AdamasV2::ProjectHirFormalNotApplicableReason::ArityMismatch
      )

      repeated_conflict = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("repeated(1_i32, true)"),
        context.candidate("repeated"),
        [project_hir_type_unifier_int32, project_hir_type_unifier_bool],
        context.sources
      )
      repeated_conflict.should be_a(AdamasV2::ProjectHirFormalNotApplicable)
      repeated_conflict.as(AdamasV2::ProjectHirFormalNotApplicable).reason.should eq(
        AdamasV2::ProjectHirFormalNotApplicableReason::RepeatedTypeVariableMismatch
      )
    end
  end

  it "keeps unsupported and later same-name candidates as Unknown instead of discarding them" do
    with_project_hir_type_unifier_context do |context|
      overloads = context.catalog.templates.select { |template| template.event.name == "overloaded" }
      overloads.size.should eq(2)
      overloaded_site = context.site("overloaded(1_i32)")
      generic_candidate = context.candidate("overloaded", forall: true)
      concrete_candidate = context.candidate("overloaded", forall: false)
      generic_candidate.event.span.start_byte.should be < overloaded_site.call_span.start_byte
      concrete_candidate.event.span.start_byte.should be > overloaded_site.call_span.start_byte

      generic = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        overloaded_site,
        generic_candidate,
        [project_hir_type_unifier_int32],
        context.sources
      )
      generic.should be_a(AdamasV2::ProjectHirFormalApplicable)

      concrete = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        overloaded_site,
        concrete_candidate,
        [project_hir_type_unifier_int32],
        context.sources
      )
      concrete.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      concrete.as(AdamasV2::ProjectHirFormalApplicabilityUnknown).reason.should eq(
        AdamasV2::ProjectHirFormalUnknownReason::UnsupportedFormalType
      )

      {"unbound(1_i32)", "qualified(1_i32)", "rooted(1_i32)", "concrete(1_i32)", "defaulted()"}.each do |fragment|
        name = fragment.split('(').first
        result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          context.site(fragment),
          context.candidate(name, forall: name != "concrete" && name != "unbound"),
          fragment == "defaulted()" ? [] of AdamasV2::ProjectHirTypeKey : [project_hir_type_unifier_int32],
          context.sources
        )
        result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      end
    end
  end

  it "refuses unsupported binding forms and preserves declaration-specific forall identity" do
    with_project_hir_type_unifier_context do |context|
      named = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("repeated(left: 1_i32, right: 2_i32)"),
        context.candidate("repeated"),
        [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
        context.sources
      )
      named.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

      block_site = context.index.inventory.call_sites.find do |site|
        site.name == "repeated" && site.invocation_kind.call_with_block?
      end.not_nil!
      block = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        block_site,
        context.candidate("repeated"),
        [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
        context.sources
      )
      block.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

      receiver_site = context.index.inventory.call_sites.find do |site|
        site.name == "echo" && site.call_form.try(&.receiver_parenthesized?)
      end.not_nil!
      receiver = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        receiver_site,
        context.candidate("echo"),
        [project_hir_type_unifier_int32],
        context.sources
      )
      receiver.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

      repeated_variable = AdamasV2::ProjectHirForallTypeVariableKey.new(
        context.candidate("repeated").event.source_ref,
        0
      )
      alpha_variable = AdamasV2::ProjectHirForallTypeVariableKey.new(
        context.candidate("alpha").event.source_ref,
        0
      )
      repeated_variable.should_not eq(alpha_variable)
      alpha = AdamasV2::ProjectHirTypeUnifier.match_formals(
        context.index,
        context.site("alpha(1_i32)"),
        context.candidate("alpha"),
        [repeated_variable],
        context.sources
      )
      alpha.should be_a(AdamasV2::ProjectHirFormalApplicable)
      alpha.as(AdamasV2::ProjectHirFormalApplicable).type_bindings.first.argument.should eq(repeated_variable)
    end
  end

  it "returns Unknown for foreign source occurrences or stale actual type-variable handles" do
    with_project_hir_type_unifier_context do |context|
      foreign = ProjectHirTypeUnifierSpecContext.new
      begin
        local_template = context.candidate("repeated")
        local_key = AdamasV2::ProjectHirForallTypeVariableKey.new(local_template.event.source_ref, 0)
        foreign_site = foreign.site("repeated(1_i32, 2_i32)")
        foreign_site_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          foreign_site,
          local_template,
          [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
          context.sources
        )
        foreign_site_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

        foreign_template_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          context.site("repeated(1_i32, 2_i32)"),
          foreign.candidate("repeated"),
          [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
          context.sources
        )
        foreign_template_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

        local_event = local_template.event
        foreign_signature = foreign.candidate("repeated").signature.not_nil!
        forged_event = AdamasV2::ProjectDeclarationEvent.new(
          local_event.declaration,
          local_event.lexical_owner,
          local_event.lexical_owner_namespace,
          local_event.source_capture_event_ordinal,
          local_event.project_source_capture_event_ordinal,
          local_event.full_source_event_ordinal,
          local_event.project_full_source_event_ordinal,
          local_event.syntax_kind,
          local_event.declaration_kind,
          local_event.callable_owner_category,
          local_event.receiver_category,
          local_event.name,
          local_event.span,
          local_event.name_span,
          local_event.visibility,
          local_event.name_path,
          foreign_signature,
          local_event.receiver,
          local_event.generic_parameter_list,
          local_event.callable_forall_list
        )
        forged_template = AdamasV2::ProjectCallableCandidateTemplate.new(forged_event, nil)
        forged_signature_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          context.site("repeated(1_i32, 2_i32)"),
          forged_template,
          [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
          context.sources
        )
        forged_signature_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

        wrong_snapshot_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          context.site("repeated(1_i32, 2_i32)"),
          local_template,
          [project_hir_type_unifier_int32, project_hir_type_unifier_int32],
          foreign.sources
        )
        wrong_snapshot_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)

        stale_key = AdamasV2::ProjectHirForallTypeVariableKey.new(foreign.candidate("alpha").event.source_ref, 0)
        stale_key_result = AdamasV2::ProjectHirTypeUnifier.match_formals(
          context.index,
          context.site("repeated(1_i32, 2_i32)"),
          local_template,
          [stale_key, local_key],
          context.sources
        )
        stale_key_result.should be_a(AdamasV2::ProjectHirFormalApplicabilityUnknown)
      ensure
        foreign.close
      end
    end
  end
end
