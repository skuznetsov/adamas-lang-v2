require "spec"
require "file_utils"
require "random/secure"
require "../../src/adamas_v2"
require "../../src/adamas_v2/native/project_call_resolver"
require "../../src/adamas_v2/native/project_scalar_lowering"

private class ProjectNominalInventoryWorkspace
  getter root : String

  @owned : Bool
  @identity : File::Info?

  def initialize(@root_source : String, @helper_source : String)
    @root = ""
    @owned = false
    @identity = nil
    8.times do
      candidate = File.join(Dir.tempdir, "adamas-v2-nominal-inventory-#{Random::Secure.rand(UInt64).to_s(16)}")
      begin
        Dir.mkdir(candidate, 0o700)
      rescue File::AlreadyExistsError
        next
      end
      @root = candidate
      @owned = true
      @identity = File.info(candidate, false)
      break
    end
    raise "could not reserve a private nominal-inventory workspace" unless @owned
    begin
      verify_identity!
      FileUtils.mkdir_p(File.join(@root, "lib"), 0o700)
      File.write(File.join(@root, "main.cr"), @root_source)
      File.write(File.join(@root, "lib/candidate.cr"), @helper_source)
    rescue error : Exception
      remove
      raise error
    end
  end

  def absolute(path : String) : String
    File.expand_path(path, @root)
  end

  def remove : Nil
    return unless @owned
    current = File.info?(@root, false)
    return unless current && current.directory? && !current.symlink?
    return unless identity = @identity
    return unless identity.same_file?(current)
    FileUtils.rm_rf(@root)
    @owned = false
    @identity = nil
  end

  private def verify_identity! : Nil
    info = File.info(@root, false)
    raise "nominal-inventory workspace is not a real directory" unless info.directory? && !info.symlink?
    raise "nominal-inventory workspace is not mode 0700" unless info.permissions.value == 0o700
    raise "nominal-inventory workspace identity changed" unless identity = @identity
    raise "nominal-inventory workspace identity changed" unless identity.same_file?(info)
  end
end

private class ProjectNominalInventoryParserPort < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def project_nominal_inventory_parse(workspace : ProjectNominalInventoryWorkspace) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "project-nominal-static-inventory-spec",
    resolution_root_id: "project-nominal-static-inventory-root"
  )
  session_budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 65_536_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: ProjectNominalInventoryParserPort.new,
    budget: session_budget
  ).run(root_path: workspace.absolute("main.cr"))
end

private def project_nominal_inventory_budget : AdamasV2::ProjectNominalIndexBudget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 2,
    max_nodes: 20_000_i64,
    max_require_edges: 1_i64,
    max_events: 20_000_i64,
    max_unit_depth: 1,
    max_ast_depth: 256,
    max_total_source_bytes: 65_536_i64
  )
end

private def project_nominal_inventory_origins(workspace : ProjectNominalInventoryWorkspace) : AdamasV2::ProjectSourceOrigins
  parsed = project_nominal_inventory_parse(workspace)
  parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
  parsed.sources.units.size.should eq(2)
  sealed = AdamasV2::ProjectSourceOrigins.seal(parsed, project_nominal_inventory_budget)
  sealed.should be_a(AdamasV2::ProjectSourceOriginsSealed)
  sealed.as(AdamasV2::ProjectSourceOriginsSealed).origins
end

private def project_nominal_inventory_build(origins : AdamasV2::ProjectSourceOrigins) : AdamasV2::ProjectNominalStaticMethodInventory
  AdamasV2::ProjectNominalStaticMethodInventory.build(
    origins,
    project_nominal_inventory_budget,
    AdamasV2::ScalarCompileBudget.new
  )
end

private def project_nominal_inventory_root_path(
  root : AdamasV2::ProjectSourceOrigin,
  owner_name : String,
) : AdamasV2::ProjectNominalNodeRef
  node = root.tree.nodes.find do |candidate|
    candidate.kind.path? &&
      String.new(root.revision.bytes[candidate.span.start_byte.to_i...candidate.span.end_byte.to_i]) == owner_name
  end.not_nil!
  AdamasV2::ProjectNominalNodeRef.new(root.unit_key, root.revision, root.tree.arena_id, node.ref)
end

private def project_nominal_inventory_claim(
  root : AdamasV2::ProjectSourceOrigin,
  inventory : AdamasV2::ProjectNominalStaticMethodInventory,
  owner_name : String = "Counter",
)
  path_ref = project_nominal_inventory_root_path(root, owner_name)
  snapshot = inventory.project_snapshot
  namespace = snapshot.root_namespace_ref
  query = snapshot.query_nominal_path(path_ref, namespace, AdamasV2::ProjectNominalLookupMode::NominalPath)
  query.should be_a(AdamasV2::ProjectNominalPathFound)
  claim = query.as(AdamasV2::ProjectNominalPathFound)
  entry = inventory.resolve!(path_ref, namespace, claim)
  {path_ref, namespace, claim, entry}
end

private def project_nominal_inventory_program(
  origins : AdamasV2::ProjectSourceOrigins,
  methods : AdamasV2::ProjectNominalStaticMethodInventory,
  budget : AdamasV2::ScalarCompileBudget = AdamasV2::ScalarCompileBudget.new,
)
  functions = AdamasV2::ProjectFunctionInventory.build(origins)
  lowered = AdamasV2::ProjectScalarProgramLowerer.new(
    origins,
    functions,
    origins.root_origin,
    nominal_method_inventory: methods
  ).lower(budget)
  raise "nominal static-method project lowering failed: #{lowered.unavailable.try(&.diagnostic.message)}" unless program = lowered.program
  {functions, program}
end

module AdamasV2
  # These adversarial values are test-local. Production constructors and
  # visibility remain unchanged; the probes verify rejection ordering.
  private class ProjectInventoryHostileNestedTableOwner < NominalStaticMethodTableOwner
    getter hash_calls : Int32
    getter equality_calls : Int32

    def initialize(nonce : UInt64)
      super(nonce)
      @hash_calls = 0
      @equality_calls = 0
    end

    def hash(hasher)
      @hash_calls += 1
      super
    end

    def ==(other : NominalStaticMethodTableOwner) : Bool
      @equality_calls += 1
      true
    end
  end

  private class ProjectInventoryDispatchMethodRef < NominalStaticMethodRef
    getter hash_calls : Int32
    getter slot_calls : Int32
    getter validate_calls : Int32

    def initialize(owner : NominalStaticMethodTableOwner, slot : Int64)
      super(owner, slot)
      @hash_calls = 0
      @slot_calls = 0
      @validate_calls = 0
    end

    def hash(hasher)
      @hash_calls += 1
      super
    end

    def slot : Int64
      @slot_calls += 1
      0_i64
    end

    def validate_for!(expected_owner : NominalStaticMethodTableOwner, record_count : Int64) : Nil
      @validate_calls += 1
    end

    def reset_dispatches! : Nil
      @hash_calls = 0
      @slot_calls = 0
      @validate_calls = 0
    end
  end

  private class ProjectInventoryHostileMethodMap < Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
    getter dispatches : Int32
    getter each_calls : Int32
    getter lookup_calls : Int32
    getter dup_calls : Int32

    def initialize
      super
      @dispatches = 0
      @each_calls = 0
      @lookup_calls = 0
      @dup_calls = 0
    end

    def reset_dispatches! : Nil
      @dispatches = 0
      @each_calls = 0
      @lookup_calls = 0
      @dup_calls = 0
    end

    def each(&block : {NominalStaticMethodRef, ProjectNominalStaticMethodEntry} ->) : Nil
      @dispatches += 1
      @each_calls += 1
      raise "hostile nominal-method map each dispatched"
    end

    def [](reference) : ProjectNominalStaticMethodEntry
      @dispatches += 1
      @lookup_calls += 1
      raise "hostile nominal-method map [] dispatched"
    end

    def []?(reference) : ProjectNominalStaticMethodEntry?
      @dispatches += 1
      @lookup_calls += 1
      raise "hostile nominal-method map []? dispatched"
    end

    def size : Int32
      @dispatches += 1
      raise "hostile nominal-method map size dispatched"
    end

    def keys : Array(NominalStaticMethodRef)
      @dispatches += 1
      raise "hostile nominal-method map keys dispatched"
    end

    def dup : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      @dispatches += 1
      @dup_calls += 1
      raise "hostile nominal-method map dup dispatched"
    end
  end

  private class ProjectInventoryHostileEmissionMap < Hash(NominalStaticMethodRef, ScalarEmissionEntry)
    getter dispatches : Int32
    getter each_calls : Int32
    getter lookup_calls : Int32
    getter dup_calls : Int32

    def initialize
      super
      @dispatches = 0
      @each_calls = 0
      @lookup_calls = 0
      @dup_calls = 0
    end

    def reset_dispatches! : Nil
      @dispatches = 0
      @each_calls = 0
      @lookup_calls = 0
      @dup_calls = 0
    end

    def each(&block : {NominalStaticMethodRef, ScalarEmissionEntry} ->) : Nil
      @dispatches += 1
      @each_calls += 1
      raise "hostile nominal-emission map each dispatched"
    end

    def [](reference) : ScalarEmissionEntry
      @dispatches += 1
      @lookup_calls += 1
      raise "hostile nominal-emission map [] dispatched"
    end

    def []?(reference) : ScalarEmissionEntry?
      @dispatches += 1
      @lookup_calls += 1
      raise "hostile nominal-emission map []? dispatched"
    end

    def size : Int32
      @dispatches += 1
      raise "hostile nominal-emission map size dispatched"
    end

    def keys : Array(NominalStaticMethodRef)
      @dispatches += 1
      raise "hostile nominal-emission map keys dispatched"
    end

    def dup : Hash(NominalStaticMethodRef, ScalarEmissionEntry)
      @dispatches += 1
      @dup_calls += 1
      raise "hostile nominal-emission map dup dispatched"
    end
  end

  def self.project_inventory_hostile_method_ref(index : NominalStaticMethodIndex, slot : Int64) : NominalStaticMethodRef
    ProjectInventoryDispatchMethodRef.new(index.table_owner, slot)
  end

  def self.project_inventory_hostile_ref_counts(reference : NominalStaticMethodRef) : Tuple(Int32, Int32, Int32)
    hostile = reference.as(ProjectInventoryDispatchMethodRef)
    {hostile.hash_calls, hostile.slot_calls, hostile.validate_calls}
  end

  def self.project_inventory_hostile_method_map(
    program : ProjectScalarProgram,
  ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
    hostile = ProjectInventoryHostileMethodMap.new
    program.reachable_nominal_methods.each { |reference, entry| hostile[reference] = entry }
    hostile.reset_dispatches!
    hostile
  end

  def self.project_inventory_hostile_method_map_with_ref_subclass(
    index : NominalStaticMethodIndex,
    entry : ProjectNominalStaticMethodEntry,
  ) : Tuple(Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry), NominalStaticMethodRef)
    hostile_ref = ProjectInventoryDispatchMethodRef.new(index.table_owner, entry.method_record.reference.slot)
    hostile = {} of NominalStaticMethodRef => ProjectNominalStaticMethodEntry
    hostile[hostile_ref] = entry
    hostile_ref.reset_dispatches!
    {hostile, hostile_ref}
  end

  def self.project_inventory_hostile_emission_probe(
    program : ProjectScalarProgram,
    methods : ProjectNominalStaticMethodInventory,
    functions : ProjectFunctionInventory,
    entry : ProjectNominalStaticMethodEntry,
  ) : Tuple(Bool, Int32, Int32, Int32, Int32, Tuple(Int32, Int32, Int32))
    entries = ProjectNominalStaticMethodEmissionValidator.build_entries(
      program,
      methods,
      functions.candidate_count,
      ScalarCompileBudget.new
    )
    valid_entry = entries[entry.method_record.reference]
    hostile_ref = ProjectInventoryDispatchMethodRef.new(entry.method_index.table_owner, entry.method_record.reference.slot)
    hostile = ProjectInventoryHostileEmissionMap.new
    hostile[hostile_ref] = valid_entry
    hostile.reset_dispatches!
    hostile_ref.reset_dispatches!
    target = program.main.nodes.find do |node|
      node.kind.function_call? && node.call_target.try { |candidate| candidate.nominal_static_method_ref != nil } == true
    end.not_nil!.call_target.not_nil!
    begin
      ProjectNominalStaticMethodEmissionValidator.resolve(
        program,
        methods,
        hostile,
        functions.candidate_count,
        target
      )
      {false, hostile.dispatches, hostile.each_calls, hostile.lookup_calls, hostile.dup_calls,
       {hostile_ref.hash_calls, hostile_ref.slot_calls, hostile_ref.validate_calls}}
    rescue error : Exception
      {error.is_a?(ArgumentError), hostile.dispatches, hostile.each_calls, hostile.lookup_calls, hostile.dup_calls,
       {hostile_ref.hash_calls, hostile_ref.slot_calls, hostile_ref.validate_calls}}
    end
  end

  def self.project_inventory_hostile_emission_ref_probe(
    program : ProjectScalarProgram,
    methods : ProjectNominalStaticMethodInventory,
    functions : ProjectFunctionInventory,
    entry : ProjectNominalStaticMethodEntry,
  ) : Tuple(Bool, Tuple(Int32, Int32, Int32))
    entries = ProjectNominalStaticMethodEmissionValidator.build_entries(
      program,
      methods,
      functions.candidate_count,
      ScalarCompileBudget.new
    )
    valid_entry = entries[entry.method_record.reference]
    hostile_ref = ProjectInventoryDispatchMethodRef.new(entry.method_index.table_owner, entry.method_record.reference.slot)
    supplied = {} of NominalStaticMethodRef => ScalarEmissionEntry
    supplied[hostile_ref] = valid_entry
    hostile_ref.reset_dispatches!
    target = program.main.nodes.find do |node|
      node.kind.function_call? && node.call_target.try { |candidate| candidate.nominal_static_method_ref != nil } == true
    end.not_nil!.call_target.not_nil!
    begin
      ProjectNominalStaticMethodEmissionValidator.resolve(
        program,
        methods,
        supplied,
        functions.candidate_count,
        target
      )
      {false, project_inventory_hostile_ref_counts(hostile_ref)}
    rescue error : Exception
      {error.is_a?(ArgumentError), project_inventory_hostile_ref_counts(hostile_ref)}
    end
  end

  def self.project_inventory_reject_hostile_method_map_without_dispatch(
    program : ProjectScalarProgram,
    methods : ProjectNominalStaticMethodInventory,
    supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
  ) : Tuple(Bool, Int32, Int32, Int32, Int32)
    map = supplied.as(ProjectInventoryHostileMethodMap)
    begin
      ProjectNominalStaticMethodProgramValidator.validate!(
        program.source_origins,
        program.inventory,
        methods,
        program.root_origin,
        program.main,
        supplied,
        ScalarCompileBudget.new
      )
      {false, map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
    rescue error : Exception
      {error.is_a?(ArgumentError), map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
    end
  end

  def self.project_inventory_reject_hostile_method_ref_map_without_dispatch(
    program : ProjectScalarProgram,
    methods : ProjectNominalStaticMethodInventory,
    supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
    hostile_ref : NominalStaticMethodRef,
  ) : Tuple(Bool, Tuple(Int32, Int32, Int32))
    begin
      ProjectNominalStaticMethodProgramValidator.validate!(
        program.source_origins,
        program.inventory,
        methods,
        program.root_origin,
        program.main,
        supplied,
        ScalarCompileBudget.new
      )
      {false, project_inventory_hostile_ref_counts(hostile_ref)}
    rescue error : Exception
      {error.is_a?(ArgumentError), project_inventory_hostile_ref_counts(hostile_ref)}
    end
  end

  def self.project_inventory_reissue_entry_rejected?(
    inventory : ProjectNominalStaticMethodInventory,
    entry : ProjectNominalStaticMethodEntry,
  ) : Bool
    # Keep the inventory issuer private: only this in-module probe makes a
    # different issuer and verifies that it cannot mint an accepted entry.
    issuer = ProjectNominalStaticMethodInventoryOwner.issue
    reissued = ProjectNominalStaticMethodEntry.issue(
      issuer,
      entry.slot,
      entry.source_owner_ref,
      entry.origin,
      entry.method_index,
      entry.method_record
    )
    begin
      inventory.authenticate_entry!(reissued)
      false
    rescue ArgumentError
      true
    end
  end

  class ProjectScalarProgram
    # These test-only instance probes mutate the private map from inside the
    # instance; Crystal rejects receiver-qualified assignment from class probes.
    def project_inventory_hostile_getter_probe(
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
    ) : Tuple(Bool, Int32, Int32, Int32, Int32)
      original = @reachable_nominal_methods
      @reachable_nominal_methods = supplied
      begin
        reachable_nominal_methods
        map = supplied.as(ProjectInventoryHostileMethodMap)
        {false, map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
      rescue error : Exception
        map = supplied.as(ProjectInventoryHostileMethodMap)
        {error.is_a?(ArgumentError), map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
      ensure
        @reachable_nominal_methods = original
      end
    end

    def project_inventory_hostile_getter_ref_probe(
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      hostile_ref : NominalStaticMethodRef,
    ) : Tuple(Bool, Tuple(Int32, Int32, Int32))
      original = @reachable_nominal_methods
      @reachable_nominal_methods = supplied
      begin
        reachable_nominal_methods
        {false, AdamasV2.project_inventory_hostile_ref_counts(hostile_ref)}
      rescue error : Exception
        {error.is_a?(ArgumentError), AdamasV2.project_inventory_hostile_ref_counts(hostile_ref)}
      ensure
        @reachable_nominal_methods = original
      end
    end

    def self.project_inventory_hostile_constructor_probe(
      program : ProjectScalarProgram,
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
    ) : Tuple(Bool, Int32, Int32, Int32, Int32)
      begin
        new(
          program.source_origins,
          program.inventory,
          program.root_origin,
          program.main,
          program.root_statement_refs,
          program.reachable_bodies,
          program.nominal_method_inventory,
          supplied
        )
        map = supplied.as(ProjectInventoryHostileMethodMap)
        {false, map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
      rescue error : Exception
        map = supplied.as(ProjectInventoryHostileMethodMap)
        {error.is_a?(ArgumentError), map.dispatches, map.each_calls, map.lookup_calls, map.dup_calls}
      end
    end

    def self.project_inventory_hostile_constructor_ref_probe(
      program : ProjectScalarProgram,
      supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
      hostile_ref : NominalStaticMethodRef,
    ) : Tuple(Bool, Tuple(Int32, Int32, Int32))
      begin
        new(
          program.source_origins,
          program.inventory,
          program.root_origin,
          program.main,
          program.root_statement_refs,
          program.reachable_bodies,
          program.nominal_method_inventory,
          supplied
        )
        {false, AdamasV2.project_inventory_hostile_ref_counts(hostile_ref)}
      rescue error : Exception
        {error.is_a?(ArgumentError), AdamasV2.project_inventory_hostile_ref_counts(hostile_ref)}
      end
    end
  end

  # Detects any virtual NodeRef operation after a hostile subclass is installed
  # into a valid ScalarNode. Setup dispatch is reset before validator entry.
  private class ProjectInventoryDispatchNodeRef < NodeRef
    getter validate_calls : Int32
    getter hash_calls : Int32
    getter equality_calls : Int32
    getter index_calls : Int32
    getter owner_calls : Int32

    @probe_owner : ArenaId
    @probe_index : Int64

    def initialize(owner : ArenaId, index : Int64)
      super(owner, index)
      @probe_owner = owner
      @probe_index = index
      @validate_calls = 0
      @hash_calls = 0
      @equality_calls = 0
      @index_calls = 0
      @owner_calls = 0
    end

    def validate_for!(expected_owner : ArenaId, node_count : Int64) : Nil
      @validate_calls += 1
      super(expected_owner, node_count)
    end

    def hash(hasher)
      @hash_calls += 1
      super(hasher)
    end

    def ==(other : NodeRef) : Bool
      @equality_calls += 1
      super(other)
    end

    def index : Int64
      @index_calls += 1
      @probe_index
    end

    def owner : ArenaId
      @owner_calls += 1
      @probe_owner
    end

    def reset_dispatches! : Nil
      @validate_calls = 0
      @hash_calls = 0
      @equality_calls = 0
      @index_calls = 0
      @owner_calls = 0
    end

    def dispatch_counts : Tuple(Int32, Int32, Int32, Int32, Int32)
      {@validate_calls, @hash_calls, @equality_calls, @index_calls, @owner_calls}
    end
  end

  # White-box mutation happens only after ScalarTree and ProjectScalarProgram
  # have been built from valid compiler-produced nodes.
  class ScalarNode
    def project_inventory_replace_ref_for_test!(reference : NodeRef) : Nil
      @ref = reference
    end

    def project_inventory_replace_children_for_test!(references : Array(NodeRef)) : Nil
      @children = references.dup
    end

    def project_inventory_replace_function_syntax_ref_for_test!(reference : NodeRef) : Nil
      @function_syntax_ref = reference
    end

    def project_inventory_replace_call_target_for_test!(target : ScalarCallTarget) : Nil
      @call_target = target
    end
  end

  class ScalarTree
    def project_inventory_replace_root_for_test!(reference : NodeRef) : Nil
      @root = reference
    end
  end

  def self.project_inventory_rebind_nominal_argument_for_test!(
    program : ProjectScalarProgram,
    replacement : NodeRef,
  ) : ScalarNode
    scalar = project_inventory_method_call_node(program)
    raise ArgumentError.new("test nominal call must have exactly one scalar argument") unless scalar.children.size == 1
    scalar.project_inventory_replace_children_for_test!([replacement])
    scalar
  end

  def self.project_inventory_dispatch_ref(reference : NodeRef) : ProjectInventoryDispatchNodeRef
    ProjectInventoryDispatchNodeRef.new(reference.owner, reference.index)
  end

  def self.project_inventory_method_call_node(program : ProjectScalarProgram) : ScalarNode
    program.main.nodes.find do |node|
      node.kind.function_call? && !node.nominal_static_method_ref.nil?
    end.not_nil!
  end

  def self.project_inventory_helper_call_node(
    methods : ProjectNominalStaticMethodInventory,
    owner_name : String,
  ) : ScalarNode
    entry = methods.entries.find { |candidate| candidate.method_record.owner_name == owner_name }.not_nil!
    entry.method_record.body.nodes.find do |node|
      node.kind.function_call? && node.call_target.try(&.nominal_static_method?) == true
    end.not_nil!
  end

  # The test-local facade keeps the production graph validator private while
  # letting an adversary authenticate the inventory before mutating a body.
  private class ProjectInventoryPreparedHelperGraphProbe
    @validator : ProjectNominalStaticMethodHelperGraphValidator

    def initialize(
      origins : ProjectSourceOrigins,
      methods : ProjectNominalStaticMethodInventory,
      budget : ScalarCompileBudget,
      span : SourceSpan,
    )
      @validator = ProjectNominalStaticMethodHelperGraphValidator.new(origins, methods, budget, span)
    end

    def reachable_from!(
      roots : Array(NominalStaticMethodRef),
      budget : ScalarCompileBudget,
      span : SourceSpan,
    ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
      @validator.reachable_from!(roots, budget, span)
    end
  end

  def self.project_inventory_prepare_helper_graph(
    origins : ProjectSourceOrigins,
    methods : ProjectNominalStaticMethodInventory,
    budget : ScalarCompileBudget,
    span : SourceSpan,
  ) : ProjectInventoryPreparedHelperGraphProbe
    ProjectInventoryPreparedHelperGraphProbe.new(origins, methods, budget, span)
  end

  def self.project_inventory_helper_graph_reachable_from!(
    probe : ProjectInventoryPreparedHelperGraphProbe,
    roots : Array(NominalStaticMethodRef),
    budget : ScalarCompileBudget,
    span : SourceSpan,
  ) : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry)
    probe.reachable_from!(roots, budget, span)
  end

  def self.project_inventory_hostile_nested_table_owner : NominalStaticMethodTableOwner
    ProjectInventoryHostileNestedTableOwner.new(Random::Secure.rand(UInt64))
  end

  def self.project_inventory_hostile_nested_table_owner_counts(
    owner : NominalStaticMethodTableOwner,
  ) : Tuple(Int32, Int32)
    hostile = owner.as(ProjectInventoryHostileNestedTableOwner)
    {hostile.hash_calls, hostile.equality_calls}
  end

  def self.project_inventory_inject_dispatch_ref(
    program : ProjectScalarProgram,
    surface : String,
  ) : ProjectInventoryDispatchNodeRef
    main = program.main
    case surface
    when "main.root"
      hostile = project_inventory_dispatch_ref(main.root)
      main.project_inventory_replace_root_for_test!(hostile)
      hostile
    when "scalar.ref"
      scalar = project_inventory_method_call_node(program)
      hostile = project_inventory_dispatch_ref(scalar.ref)
      scalar.project_inventory_replace_ref_for_test!(hostile)
      hostile
    when "sequence child ref"
      sequence = main.nodes.find(&.kind.sequence?).not_nil!
      children = sequence.children
      child = children.first? || raise ArgumentError.new("test sequence has no child ref")
      hostile = project_inventory_dispatch_ref(child)
      children[0] = hostile
      sequence.project_inventory_replace_children_for_test!(children)
      hostile
    when "function syntax ref"
      scalar = project_inventory_method_call_node(program)
      syntax_ref = scalar.function_syntax_ref || raise ArgumentError.new("test call has no source syntax ref")
      hostile = project_inventory_dispatch_ref(syntax_ref)
      scalar.project_inventory_replace_function_syntax_ref_for_test!(hostile)
      hostile
    else
      raise ArgumentError.new("unknown scalar ref test surface")
    end
  end

  def self.project_inventory_dispatch_ingress_results(
    program : ProjectScalarProgram,
    functions : ProjectFunctionInventory,
    methods : ProjectNominalStaticMethodInventory,
    supplied : Hash(NominalStaticMethodRef, ProjectNominalStaticMethodEntry),
    hostile : ProjectInventoryDispatchNodeRef,
  )
    direct = begin
      ProjectNominalStaticMethodProgramValidator.validate!(
        program.source_origins,
        functions,
        methods,
        program.root_origin,
        program.main,
        supplied,
        ScalarCompileBudget.new
      )
      {false, hostile.dispatch_counts}
    rescue error : Exception
      {error.is_a?(ArgumentError), hostile.dispatch_counts}
    end

    hostile.reset_dispatches!
    emission = begin
      ProjectScalarEmissionPlan.build(program)
      {false, hostile.dispatch_counts}
    rescue error : Exception
      {error.is_a?(ArgumentError), hostile.dispatch_counts}
    end
    {direct, emission}
  end
end

private def project_nominal_inventory_expect_hostile_ref_ingress(surface : String) : Nil
  workspace = ProjectNominalInventoryWorkspace.new(
    "require \"./lib/candidate\"\nCounter.answer()\n",
    "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
  )
  begin
    origins = project_nominal_inventory_origins(workspace)
    methods = project_nominal_inventory_build(origins)
    functions, program = project_nominal_inventory_program(origins, methods)
    supplied = program.reachable_nominal_methods
    hostile = AdamasV2.project_inventory_inject_dispatch_ref(program, surface)
    hostile.reset_dispatches!

    AdamasV2.project_inventory_dispatch_ingress_results(
      program,
      functions,
      methods,
      supplied,
      hostile
    ).should eq({
      {true, {0, 0, 0, 0, 0}},
      {true, {0, 0, 0, 0, 0}},
    })
  ensure
    workspace.remove
  end
end

describe AdamasV2::ProjectNominalStaticMethodInventory do
  it "maps a sole reachable later source owner to dense transport slot zero" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nOffset.answer(0)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Offset\n  def self.answer(value : Int32) : Int32\n    value * 2 + 1\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      methods.entry_count.should eq(2)
      offset = methods.entries.find { |entry| entry.method_record.owner_name == "Offset" }.not_nil!
      offset.method_record.reference.slot.should eq(1_i64)

      functions, program = project_nominal_inventory_program(origins, methods)
      program.reachable_nominal_methods.size.should eq(1)
      program.reachable_nominal_methods.has_key?(offset.method_record.reference).should be_true
      functions.candidate_count.should eq(0)

      plan = AdamasV2::ProjectScalarEmissionPlan.build(program)
      entries = plan.callable_entries
      entries.size.should eq(1)
      transported = entries.first
      transported.reference.should eq(offset.method_record.reference)
      transported.transport_slot.should eq(0)
      transported.symbol.should eq("adamas_project_method0")
      call = AdamasV2.project_inventory_method_call_node(program)
      resolved = plan.resolve(call.call_target.not_nil!)
      resolved.reference.should eq(offset.method_record.reference)
      resolved.transport_slot.should eq(0)
      resolved.symbol.should eq("adamas_project_method0")
    ensure
      workspace.remove
    end
  end

  it "rejects a same-signature sibling target substituted into a helper call" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCaller.run(41)\n",
      "class Caller\n  def self.run(value : Int32) : Int32\n    Callee.bump(value)\n  end\nend\nclass Callee\n  def self.bump(value : Int32) : Int32\n    value + 1\n  end\nend\nclass Other\n  def self.bump(value : Int32) : Int32\n    value * 2\n  end\nend\n",
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      caller = methods.entries.find { |entry| entry.method_record.owner_name == "Caller" }.not_nil!
      callee = methods.entries.find { |entry| entry.method_record.owner_name == "Callee" }.not_nil!
      other = methods.entries.find { |entry| entry.method_record.owner_name == "Other" }.not_nil!
      canonical_reachable = program.reachable_nominal_methods
      graph_budget = AdamasV2::ScalarCompileBudget.new
      graph_span = origins.root_origin.tree.resolve(origins.root_origin.tree.root).span
      graph_probe = AdamasV2.project_inventory_prepare_helper_graph(
        origins,
        methods,
        graph_budget,
        graph_span,
      )
      callee.method_record.parameter_types.should eq(other.method_record.parameter_types)
      callee.method_record.result_type.should eq(other.method_record.result_type)

      call = AdamasV2.project_inventory_helper_call_node(methods, "Caller")
      original_target = call.call_target.not_nil!
      original_target.nominal_static_method_ref.should eq(callee.method_record.reference)
      syntax_call = caller.origin.tree.resolve(call.function_syntax_ref.not_nil!)
      syntax_call.kind.call?.should be_true
      syntax_owner = caller.origin.tree.resolve(syntax_call.children.first)
      caller.origin.tree.resolve(syntax_owner.children.first).name.should eq("Callee")
      String.new(
        caller.origin.revision.bytes[
          syntax_call.span.start_byte.to_i...syntax_call.span.end_byte.to_i,
        ]
      ).should eq("Callee.bump(value)")

      original_fields = {
        call.ref,
        call.span,
        call.name,
        call.call_result_type,
        call.function_name_span,
        call.function_syntax_ref,
        call.children,
      }
      call.project_inventory_replace_call_target_for_test!(AdamasV2::ScalarCallTarget.new(other.method_record.reference))
      {
        call.ref,
        call.span,
        call.name,
        call.call_result_type,
        call.function_name_span,
        call.function_syntax_ref,
        call.children,
      }.should eq(original_fields)
      call.call_target.not_nil!.nominal_static_method_ref.should eq(other.method_record.reference)

      graph_error = expect_raises(ArgumentError) do
        AdamasV2.project_inventory_helper_graph_reachable_from!(
          graph_probe,
          [caller.method_record.reference],
          graph_budget,
          graph_span,
        )
      end
      graph_error.message.not_nil!.should contain("source-resolved")

      error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          canonical_reachable,
          AdamasV2::ScalarCompileBudget.new,
        )
      end
      error.message.not_nil!.should contain("source-resolved")
    ensure
      workspace.remove
    end
  end

  it "checks helper target owner type before nested owner hash or equality dispatch" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCaller.run()\n",
      "class Caller\n  def self.run : Int32\n    Callee.answer()\n  end\nend\nclass Callee\n  def self.answer : Int32\n    42\n  end\nend\nclass Other\n  def self.answer : Int32\n    7\n  end\nend\n",
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      caller = methods.entries.find { |entry| entry.method_record.owner_name == "Caller" }.not_nil!
      callee = methods.entries.find { |entry| entry.method_record.owner_name == "Callee" }.not_nil!
      canonical_reachable = program.reachable_nominal_methods
      call = AdamasV2.project_inventory_helper_call_node(methods, "Caller")
      graph_budget = AdamasV2::ScalarCompileBudget.new
      graph_span = origins.root_origin.tree.resolve(origins.root_origin.tree.root).span
      graph_probe = AdamasV2.project_inventory_prepare_helper_graph(
        origins,
        methods,
        graph_budget,
        graph_span,
      )
      hostile_owner = AdamasV2.project_inventory_hostile_nested_table_owner
      hostile_ref = AdamasV2::NominalStaticMethodRef.issue(
        hostile_owner,
        callee.method_record.reference.slot,
      )
      call.project_inventory_replace_call_target_for_test!(AdamasV2::ScalarCallTarget.new(hostile_ref))
      AdamasV2.project_inventory_hostile_nested_table_owner_counts(hostile_owner).should eq({0, 0})

      error = expect_raises(ArgumentError) do
        AdamasV2.project_inventory_helper_graph_reachable_from!(
          graph_probe,
          [caller.method_record.reference],
          graph_budget,
          graph_span,
        )
      end
      error.message.not_nil!.should_not be_empty
      AdamasV2.project_inventory_hostile_nested_table_owner_counts(hostile_owner).should eq({0, 0})

      program_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          canonical_reachable,
          AdamasV2::ScalarCompileBudget.new,
        )
      end
      program_error.message.not_nil!.should_not be_empty
      AdamasV2.project_inventory_hostile_nested_table_owner_counts(hostile_owner).should eq({0, 0})
    ensure
      workspace.remove
    end
  end

  it "rejects missing and extra methods in the transitive reachable map" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCaller.run()\n",
      "class Caller\n  def self.run : Int32\n    Callee.answer()\n  end\nend\nclass Callee\n  def self.answer : Int32\n    42\n  end\nend\nclass Unused\n  def self.answer : Int32\n    7\n  end\nend\n",
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      caller = methods.entries.find { |entry| entry.method_record.owner_name == "Caller" }.not_nil!
      callee = methods.entries.find { |entry| entry.method_record.owner_name == "Callee" }.not_nil!
      unused = methods.entries.find { |entry| entry.method_record.owner_name == "Unused" }.not_nil!
      canonical = program.reachable_nominal_methods
      canonical.size.should eq(2)
      canonical.has_key?(unused.method_record.reference).should be_false

      missing = canonical.dup
      missing.delete(callee.method_record.reference).should_not be_nil
      missing_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          missing,
          AdamasV2::ScalarCompileBudget.new,
        )
      end
      missing_error.message.not_nil!.should contain("reachable method map")

      extra = canonical.dup
      extra[unused.method_record.reference] = unused
      extra_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          extra,
          AdamasV2::ScalarCompileBudget.new,
        )
      end
      extra_error.message.not_nil!.should contain("transitive source call closure")
      caller.method_record.reference.slot.should eq(0_i64)
      callee.method_record.reference.slot.should eq(1_i64)
    ensure
      workspace.remove
    end
  end

  it "binds the unique method entry to the exact helper source, canonical slot, proof, and lowered body" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      inventory = project_nominal_inventory_build(origins)
      path_ref, namespace, claim, entry = project_nominal_inventory_claim(origins.root_origin, inventory)
      helper = origins.origins.find { |origin| !origin.same?(origins.root_origin) }.not_nil!
      canonical_slot = inventory.project_snapshot.slot_for_declaration(entry.source_owner_ref).not_nil!

      entry.class.should eq(AdamasV2::ProjectNominalStaticMethodEntry)
      entry.origin.same?(helper).should be_true
      entry.source_owner_ref.unit_key.should eq(helper.unit_key)
      entry.source_owner_ref.source_revision.same?(helper.revision).should be_true
      entry.slot.same?(canonical_slot).should be_true
      claim.slot.same?(canonical_slot).should be_true
      entry.method_record.owner_name.should eq("Counter")
      entry.method_record.definition_name.should eq("answer")
      entry.method_record.owner_proof.declaration_ref.should eq(entry.source_owner_ref.node_ref)
      entry.method_record.body.revision.same?(helper.revision).should be_true
      entry.method_record.body.result_type.should eq(AdamasV2::ScalarValueType::Int32)
      entry.method_index.resolve(entry.method_record.reference).reference.should eq(entry.method_record.reference)
      inventory.resolve!(path_ref, namespace, claim).same_binding?(entry).should be_true
    ensure
      workspace.remove
    end
  end

  it "rejects rebinding a method argument to an earlier same-typed source literal at both ingresses" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\n41\nCounter.answer(41)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      call = AdamasV2.project_inventory_method_call_node(program)
      original_argument = call.children.first
      original_literal = program.main.resolve(original_argument)
      original_literal.kind.should eq(AdamasV2::ScalarNodeKind::Int32Literal)
      original_literal.value.should eq(41)

      earlier_literal = program.main.nodes.find do |candidate|
        candidate.kind.int32_literal? && candidate.value == 41 &&
          candidate.span.start_byte < original_literal.span.start_byte
      end.not_nil!
      earlier_literal.ref.should_not eq(original_argument)
      earlier_literal.span.start_byte.should be < original_literal.span.start_byte
      program.main.value_type(earlier_literal.ref).should eq(program.main.value_type(original_argument))
      earlier_literal.ref.owner.should eq(program.main.arena_id)

      target = call.call_target.not_nil!
      syntax_ref = call.function_syntax_ref.not_nil!
      call_span = call.span
      rebound = AdamasV2.project_inventory_rebind_nominal_argument_for_test!(program, earlier_literal.ref)
      rebound.call_target.should be(target)
      rebound.function_syntax_ref.should eq(syntax_ref)
      rebound.span.should eq(call_span)
      rebound.children.should eq([earlier_literal.ref])

      # Forward-reference preflight must accept this well-ordered same-arena
      # ref. The later failure therefore comes from binding its source span to
      # the call's exact argument, not from malformed child ordering.
      AdamasV2::ProjectNominalStaticMethodProgramValidator.preflight_main_references!(
        origins.root_origin,
        program.main,
        AdamasV2::ScalarCompileBudget.new,
      )

      program_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          program.reachable_nominal_methods,
          AdamasV2::ScalarCompileBudget.new,
        )
      end
      program_error.message.not_nil!.should contain("method argument")
      program_error.message.not_nil!.should contain("source span")

      emission_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectScalarEmissionPlan.build(program)
      end
      emission_error.message.not_nil!.should contain("method argument")
      emission_error.message.not_nil!.should contain("source span")
    ensure
      workspace.remove
    end
  end

  it "rejects emission parameter type drift and count inflation while preserving transport identity" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer(41)\n",
      "class Counter\n  def self.answer(value : Int32) : Int32\n    value + 1\n  end\nend\n",
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      canonical = methods.entries.first
      reference = canonical.method_record.reference
      entries = AdamasV2::ProjectNominalStaticMethodEmissionValidator.build_entries(
        program,
        methods,
        functions.candidate_count,
        AdamasV2::ScalarCompileBudget.new,
      )
      entry = entries[reference]
      entry.parameter_types.should eq([AdamasV2::ScalarValueType::Int32])
      target = AdamasV2.project_inventory_method_call_node(program).call_target.not_nil!
      target.nominal_static_method_ref.should eq(reference)

      forged = AdamasV2::ScalarEmissionEntry.issue(
        entry.reference,
        entry.transport_slot,
        entry.symbol,
        entry.body,
        [AdamasV2::ScalarValueType::Bool],
        entry.result_type,
      )
      forged.reference.should eq(entry.reference)
      forged.transport_slot.should eq(entry.transport_slot)
      forged.symbol.should eq(entry.symbol)
      forged.body.should be(entry.body)
      forged.result_type.should eq(entry.result_type)
      forged.parameter_types.should eq([AdamasV2::ScalarValueType::Bool])
      supplied = entries.dup
      supplied[reference] = forged

      error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodEmissionValidator.resolve(
          program,
          methods,
          supplied,
          functions.candidate_count,
          target,
        )
      end
      error.message.not_nil!.should contain("source-authenticated")

      # A count mismatch must be rejected before the validator copies or
      # compares the supplied type vector. Keep the one-parameter canonical
      # record, but forge a two-element vector while preserving every other
      # transport field.
      inflated = AdamasV2::ScalarEmissionEntry.issue(
        entry.reference,
        entry.transport_slot,
        entry.symbol,
        entry.body,
        [AdamasV2::ScalarValueType::Bool, AdamasV2::ScalarValueType::Int32],
        entry.result_type,
      )
      inflated.reference.should eq(entry.reference)
      inflated.transport_slot.should eq(entry.transport_slot)
      inflated.symbol.should eq(entry.symbol)
      inflated.body.should be(entry.body)
      inflated.result_type.should eq(entry.result_type)
      inflated.parameter_count.should eq(2)
      inflated.parameter_types.should eq([
        AdamasV2::ScalarValueType::Bool,
        AdamasV2::ScalarValueType::Int32,
      ])
      supplied[reference] = inflated

      count_error = expect_raises(ArgumentError) do
        AdamasV2::ProjectNominalStaticMethodEmissionValidator.resolve(
          program,
          methods,
          supplied,
          functions.candidate_count,
          target,
        )
      end
      count_error.message.not_nil!.should contain("source-authenticated transport")
    ensure
      workspace.remove
    end
  end

  it "rejects a same-ID query from another snapshot and a copied slot object" do
    root_source = "require \"./lib/candidate\"\nCounter.answer()\n"
    helper_source = "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    workspace_a = ProjectNominalInventoryWorkspace.new(root_source, helper_source)
    workspace_b = ProjectNominalInventoryWorkspace.new(root_source, helper_source)
    begin
      origins_a = project_nominal_inventory_origins(workspace_a)
      origins_b = project_nominal_inventory_origins(workspace_b)
      inventory_a = project_nominal_inventory_build(origins_a)
      inventory_b = project_nominal_inventory_build(origins_b)
      path_a, namespace_a, _, entry_a = project_nominal_inventory_claim(origins_a.root_origin, inventory_a)
      path_b, namespace_b, claim_b, entry_b = project_nominal_inventory_claim(origins_b.root_origin, inventory_b)
      entry_a.slot.id.should eq(entry_b.slot.id)

      expect_raises(ArgumentError) do
        inventory_a.resolve!(path_a, namespace_b, claim_b)
      end
      expect_raises(ArgumentError) do
        inventory_a.resolve!(path_b, namespace_a, project_nominal_inventory_claim(origins_a.root_origin, inventory_a)[2])
      end

      slot = entry_a.slot
      clone = AdamasV2::ProjectNominalSlotView.new(
        slot.id,
        slot.parent_slot_id,
        slot.name,
        slot.kind,
        slot.is_abstract,
        slot.generic_header,
        slot.contributions,
        slot.namespace_ref
      )
      clone.same?(slot).should be_false
      copied_claim = AdamasV2::ProjectNominalPathFound.new(clone, inventory_a.project_snapshot.identity)
      expect_raises(ArgumentError) do
        inventory_a.resolve!(path_a, namespace_a, copied_claim)
      end
      copied_claim.slot.same?(slot).should be_false
    ensure
      workspace_a.remove
      workspace_b.remove
    end
  end

  it "rejects stale source refs, a foreign method table ref, and a reissued entry" do
    root_source = "require \"./lib/candidate\"\nCounter.answer()\n"
    helper_source = "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    workspace_a = ProjectNominalInventoryWorkspace.new(root_source, helper_source)
    workspace_b = ProjectNominalInventoryWorkspace.new(root_source, helper_source)
    begin
      origins_a = project_nominal_inventory_origins(workspace_a)
      origins_b = project_nominal_inventory_origins(workspace_b)
      inventory_a = project_nominal_inventory_build(origins_a)
      inventory_b = project_nominal_inventory_build(origins_b)
      path_a, namespace_a, claim_a, entry_a = project_nominal_inventory_claim(origins_a.root_origin, inventory_a)
      _, _, _, entry_b = project_nominal_inventory_claim(origins_b.root_origin, inventory_b)

      fresh_revision = AdamasV2::SourceRevision.capture(origins_a.root_origin.unit_key, origins_a.root_origin.revision.bytes)
      fresh_tree = AdamasV2::Parser.new(fresh_revision).parse.tree.not_nil!
      stale_path_node = fresh_tree.nodes.find do |node|
        node.kind.path? && String.new(fresh_revision.bytes[node.span.start_byte.to_i...node.span.end_byte.to_i]) == "Counter"
      end.not_nil!
      stale_ref = AdamasV2::ProjectNominalNodeRef.new(
        origins_a.root_origin.unit_key,
        fresh_revision,
        fresh_tree.arena_id,
        stale_path_node.ref
      )
      expect_raises(ArgumentError) do
        inventory_a.resolve!(stale_ref, namespace_a, claim_a)
      end

      expect_raises(ArgumentError) do
        inventory_a.resolve_method!(entry_b.method_record.reference)
      end
      AdamasV2.project_inventory_reissue_entry_rejected?(inventory_a, entry_a).should be_true
    ensure
      workspace_a.remove
      workspace_b.remove
    end
  end

  it "rejects two source contributions before later topology and method-profile guards" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nclass Counter\nend\n0\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      snapshot_result = AdamasV2::ProjectNominalIndexBuilder.build(origins.parsed_snapshot, project_nominal_inventory_budget)
      snapshot_result.should be_a(AdamasV2::ProjectNominalIndexed)
      snapshot = snapshot_result.as(AdamasV2::ProjectNominalIndexed).snapshot
      helper = origins.origins.find { |origin| !origin.same?(origins.root_origin) }.not_nil!
      owner = helper.tree.nodes.find(&.kind.class_def?).not_nil!
      owner_ref = AdamasV2::ProjectNominalNodeRef.new(helper.unit_key, helper.revision, helper.tree.arena_id, owner.ref)
      snapshot.slot_for_declaration(owner_ref).not_nil!.contributions.size.should eq(2)

      error = expect_raises(ArgumentError) { project_nominal_inventory_build(origins) }
      error.message.should eq("duplicate project static-method class contribution")
    ensure
      workspace.remove
    end
  end

  it "rejects a nominal method ref subclass before hash, slot, or validator overrides run" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      inventory = project_nominal_inventory_build(origins)
      _, _, _, entry = project_nominal_inventory_claim(origins.root_origin, inventory)
      hostile = AdamasV2.project_inventory_hostile_method_ref(entry.method_index, entry.method_record.reference.slot)
      AdamasV2.project_inventory_hostile_ref_counts(hostile).should eq({0, 0, 0})

      expect_raises(ArgumentError) { inventory.resolve_method!(hostile) }
      AdamasV2.project_inventory_hostile_ref_counts(hostile).should eq({0, 0, 0})
    ensure
      workspace.remove
    end
  end

  it "rejects hostile exact-map subclasses before program publication, constructor copy, or getter copy" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      (program.reachable_nominal_methods.class == Hash(AdamasV2::NominalStaticMethodRef, AdamasV2::ProjectNominalStaticMethodEntry)).should be_true

      hostile = AdamasV2.project_inventory_hostile_method_map(program)
      AdamasV2.project_inventory_reject_hostile_method_map_without_dispatch(program, methods, hostile).should eq({true, 0, 0, 0, 0})
      AdamasV2::ProjectScalarProgram.project_inventory_hostile_constructor_probe(program, hostile).should eq({true, 0, 0, 0, 0})
      program.project_inventory_hostile_getter_probe(hostile).should eq({true, 0, 0, 0, 0})

      _, _, _, entry = project_nominal_inventory_claim(origins.root_origin, methods)
      hostile_ref_map, hostile_ref = AdamasV2.project_inventory_hostile_method_map_with_ref_subclass(entry.method_index, entry)
      AdamasV2.project_inventory_reject_hostile_method_ref_map_without_dispatch(program, methods, hostile_ref_map, hostile_ref).should eq({true, {0, 0, 0}})
      AdamasV2::ProjectScalarProgram.project_inventory_hostile_constructor_ref_probe(program, hostile_ref_map, hostile_ref).should eq({true, {0, 0, 0}})
      program.project_inventory_hostile_getter_ref_probe(hostile_ref_map, hostile_ref).should eq({true, {0, 0, 0}})
      AdamasV2.project_inventory_hostile_ref_counts(hostile_ref).should eq({0, 0, 0})

      emission_probe = AdamasV2.project_inventory_hostile_emission_probe(program, methods, functions, entry)
      emission_probe.should eq({true, 0, 0, 0, 0, {0, 0, 0}})
      AdamasV2.project_inventory_hostile_emission_ref_probe(program, methods, functions, entry).should eq({true, {0, 0, 0}})

      copy = program.reachable_nominal_methods
      original_count = copy.size
      copy.clear
      program.reachable_nominal_methods.size.should eq(original_count)
      # Nominal methods retain separate authority and do not enter the free-function table.
      functions.candidate_count.should eq(0)
    ensure
      workspace.remove
    end
  end

  it "rejects a hostile nested source NodeRef before virtual dispatch in program validation" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      functions, program = project_nominal_inventory_program(origins, methods)
      supplied_methods = program.reachable_nominal_methods
      scalar = program.main.nodes.find do |node|
        node.kind.function_call? && !node.nominal_static_method_ref.nil?
      end.not_nil!
      source_ref = scalar.function_syntax_ref.not_nil!
      hostile = AdamasV2.project_inventory_dispatch_ref(source_ref)

      scalar.project_inventory_replace_function_syntax_ref_for_test!(hostile)
      hostile.reset_dispatches!
      result = begin
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          program.main,
          supplied_methods,
          AdamasV2::ScalarCompileBudget.new
        )
        {false, hostile.dispatch_counts}
      rescue error : Exception
        {error.is_a?(ArgumentError), hostile.dispatch_counts}
      end

      result.should eq({true, {0, 0, 0, 0, 0}})
    ensure
      workspace.remove
    end
  end

  it "rejects a hostile main root before validation or emission dispatch" do
    project_nominal_inventory_expect_hostile_ref_ingress("main.root")
  end

  it "rejects a hostile scalar node ref before validation or emission dispatch" do
    project_nominal_inventory_expect_hostile_ref_ingress("scalar.ref")
  end

  it "rejects a hostile sequence child ref before validation or emission dispatch" do
    project_nominal_inventory_expect_hostile_ref_ingress("sequence child ref")
  end

  it "rejects a hostile method-call syntax ref before validation or emission dispatch" do
    project_nominal_inventory_expect_hostile_ref_ingress("function syntax ref")
  end

  it "preserves exact syntax-ref foreign-arena and bounds checks at both ingresses" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)

      functions, foreign_program = project_nominal_inventory_program(origins, methods)
      foreign_call = AdamasV2.project_inventory_method_call_node(foreign_program)
      foreign_revision = AdamasV2::SourceRevision.capture(
        origins.root_origin.unit_key,
        origins.root_origin.revision.bytes
      )
      foreign_arena = AdamasV2::ArenaId.create(foreign_revision, "foreign-method-syntax")
      foreign_syntax_ref = foreign_call.function_syntax_ref.not_nil!
      foreign_call.project_inventory_replace_function_syntax_ref_for_test!(
        AdamasV2::NodeRef.new(foreign_arena, foreign_syntax_ref.index)
      )

      expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          functions,
          methods,
          origins.root_origin,
          foreign_program.main,
          foreign_program.reachable_nominal_methods,
          AdamasV2::ScalarCompileBudget.new
        )
      end
      expect_raises(AdamasV2::NodeRef::OwnerMismatchError) do
        AdamasV2::ProjectScalarEmissionPlan.build(foreign_program)
      end

      bounded_functions, bounded_program = project_nominal_inventory_program(origins, methods)
      bounded_call = AdamasV2.project_inventory_method_call_node(bounded_program)
      bounded_syntax_ref = AdamasV2::NodeRef.new(
        origins.root_origin.tree.arena_id,
        origins.root_origin.tree.node_count
      )
      bounded_call.project_inventory_replace_function_syntax_ref_for_test!(bounded_syntax_ref)

      expect_raises(AdamasV2::NodeRef::InvalidIndexError) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.validate!(
          origins,
          bounded_functions,
          methods,
          origins.root_origin,
          bounded_program.main,
          bounded_program.reachable_nominal_methods,
          AdamasV2::ScalarCompileBudget.new
        )
      end
      expect_raises(AdamasV2::NodeRef::InvalidIndexError) do
        AdamasV2::ProjectScalarEmissionPlan.build(bounded_program)
      end
    ensure
      workspace.remove
    end
  end

  it "charges main-reference preflight against the shared compile budget without resetting it" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer()\n",
      "class Counter\n  def self.answer : Int32\n    40 + 2\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      _, program = project_nominal_inventory_program(origins, methods)
      main = program.main
      root_span = origins.root_origin.tree.resolve(origins.root_origin.tree.root).span

      extra_references = 0_i64
      main.nodes.each do |node|
        extra_references += node.children.size.to_i64
        extra_references += 1_i64 unless node.function_syntax_ref.nil?
      end
      preflight_work = main.root.index + 1_i64 + extra_references
      preflight_work.should be > 0
      preflight_work.should be < AdamasV2::ScalarCompileBudget::MAX_ITEMS

      budget = AdamasV2::ScalarCompileBudget.new
      budget.consume!(
        root_span,
        AdamasV2::ScalarCompileBudget::MAX_ITEMS - preflight_work.to_i32
      )
      before = budget.used
      AdamasV2::ProjectNominalStaticMethodProgramValidator.preflight_main_references!(
        origins.root_origin,
        main,
        budget
      )
      budget.used.should eq(before + preflight_work.to_i32)
      budget.used.should eq(AdamasV2::ScalarCompileBudget::MAX_ITEMS)

      error = expect_raises(AdamasV2::ScalarBudgetExceeded) do
        AdamasV2::ProjectNominalStaticMethodProgramValidator.preflight_main_references!(
          origins.root_origin,
          main,
          budget
        )
      end
      error.range.validate_for!(origins.root_origin.revision)
      budget.used.should eq(AdamasV2::ScalarCompileBudget::MAX_ITEMS)
    ensure
      workspace.remove
    end
  end

  it "fails closed under the shared project-lowering budget with zero-argument owners" do
    workspace = ProjectNominalInventoryWorkspace.new(
      "require \"./lib/candidate\"\nCounter.answer() + Offset.answer()\n",
      "class Counter\n  def self.answer : Int32\n    42\n  end\nend\nclass Offset\n  def self.answer : Int32\n    1\n  end\nend\n"
    )
    begin
      origins = project_nominal_inventory_origins(workspace)
      methods = project_nominal_inventory_build(origins)
      methods.entry_count.should eq(2)
      methods.entries.all? { |entry| entry.method_record.parameter_count == 0 }.should be_true
      functions = AdamasV2::ProjectFunctionInventory.build(origins)
      budget = AdamasV2::ScalarCompileBudget.new
      root_span = origins.root_origin.tree.resolve(origins.root_origin.tree.root).span
      # The project lowerer's initial input charges account for two origins and
      # the single require edge; the remaining method-entry charge must include
      # both zero-parameter owners before lowerer work starts.
      budget.consume!(root_span, AdamasV2::ScalarCompileBudget::MAX_ITEMS - 3)

      lowered = AdamasV2::ProjectScalarProgramLowerer.new(
        origins,
        functions,
        origins.root_origin,
        nominal_method_inventory: methods
      ).lower(budget)

      lowered.success?.should be_false
      lowered.program.should be_nil
      unavailable = lowered.unavailable.not_nil!
      unavailable.diagnostic.code.should eq(AdamasV2::NativeDiagnosticCode::BudgetExceeded)
      range = unavailable.diagnostic.range
      range.should be_a(AdamasV2::SourceSpan)
      range.as(AdamasV2::SourceSpan).validate_for!(origins.root_origin.revision)
    ensure
      workspace.remove
    end
  end
end
