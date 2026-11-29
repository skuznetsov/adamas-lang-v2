require "file_utils"
require "random/secure"

require "../spec_helper"
require "../../src/adamas_v2"
require "../support/pinned_crystal_source_workspace"

private class ProjectSelectorRefinementSpecWorkspace
  getter root : String = ""
  @filename = "root.cr"
  @owned = false

  def initialize(extension : String = ".cr")
    raise ArgumentError.new("unsupported selector source extension") unless extension.in?(".cr", ".adm")
    parent = File.realpath(Dir.tempdir)
    32.times do
      candidate = File.join(parent, "adamas-v2-selector-#{Process.pid}-#{Random::Secure.rand(UInt64)}")
      begin
        Dir.mkdir(candidate, 0o700)
        @root = File.realpath(candidate)
        @filename = "root#{extension}"
        @owned = true
        break
      rescue File::AlreadyExistsError
      end
    end
    raise IO::Error.new("could not create an exclusive selector source directory") unless @owned
  end

  def path : String
    raise ArgumentError.new("source workspace is not owned") unless @owned && !File.symlink?(@root)
    File.join(@root, @filename)
  end

  def write(source : String) : Nil
    File.write(path, source)
  end

  def remove : Nil
    return unless @owned
    raise IO::Error.new("owned source workspace changed") if File.symlink?(@root) || !Dir.exists?(@root)
    source_path = path
    File.delete(source_path) if File.file?(source_path) && !File.symlink?(source_path)
    Dir.delete(@root)
    @owned = false
  end
end

private class ProjectSelectorRefinementSpecContext
  getter source_workspace : ProjectSelectorRefinementSpecWorkspace
  getter pin_workspace : AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace
  getter sources : AdamasV2::ProjectHirSourceSnapshot
  getter inventory : AdamasV2::ProjectDeclarationInventory
  getter event : AdamasV2::ProjectDeclarationEvent
  getter declaration : AdamasV2::ProjectHirNodeHandle
  getter environment : AdamasV2::PinnedCrystalSourceEnvironment

  def initialize(source : String, target : String, extension : String = ".cr")
    @source_workspace = ProjectSelectorRefinementSpecWorkspace.new(extension)
    @pin_workspace = AdamasV2::SpecSupport::PinnedCrystalSourceWorkspace.new
    @source_workspace.write(source)
    root_path = File.realpath(@source_workspace.path)
    provider = AdamasV2::FileSourceProvider.new(
      project_root: File.realpath(@source_workspace.root),
      workspace_id: "selector-refinement-spec", resolution_root_id: "selector-refinement-spec-root"
    )
    parsed = AdamasV2::CompileSession.new(
      source_provider: provider, unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 1, max_require_edges: 1_i64, max_dependency_depth: 1,
        max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64,
        parse_budget: AdamasV2::ParseBudget.new(max_nesting: 64, max_nodes: 20_000, max_ast_depth: 256)
      ),
      experimental_adamas: extension == ".adm",
    ).run(root_path: root_path)
    diagnostics = parsed.diagnostics.map { |d| "#{d.phase}/#{d.code}: #{d.message}" }.join("\n")
    parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase), diagnostics
    parsed.diagnostic_count.should eq(0)
    parsed.parses.values.each { |result| result.status.should eq(AdamasV2::ParseStatus::Complete) }

    @sources = AdamasV2::ProjectHirSourceSnapshot.capture(
      parsed,
      AdamasV2::ProjectNominalIndexBudget.new(
        max_units: 1, max_nodes: 20_000_i64, max_require_edges: 1_i64, max_events: 20_000_i64,
        max_unit_depth: 1, max_ast_depth: 256, max_total_source_bytes: 65_536_i64
      )
    ).as(AdamasV2::ProjectHirSourceSnapshot)
    @inventory = AdamasV2::ProjectDeclarationInventory.from_snapshot(@sources)
    @event = event_for(target)
    @declaration = @event.declaration

    pin_source_root = ENV["CRYSTAL_PATH"].split(':').last
    raise "pinned source root is unavailable to this spec process" unless pin_source_root
    {"int.cr", "bool.cr", "primitives.cr"}.each do |name|
      FileUtils.cp(File.join(pin_source_root, name), File.join(@pin_workspace.pin_src_root, name))
    end
    @environment = @pin_workspace.load_profile.as(AdamasV2::PinnedCrystalSourceEnvironment)
  end

  def event_for(name : String) : AdamasV2::ProjectDeclarationEvent
    @inventory.events.find { |candidate| candidate.name == name }.not_nil!
  end

  def declaration_for(name : String) : AdamasV2::ProjectHirNodeHandle
    event_for(name).declaration
  end

  def node(event : AdamasV2::ProjectDeclarationEvent, kind : AdamasV2::SyntaxNodeKind, name : String? = nil) : AdamasV2::ProjectHirNodeHandle
    tree = @sources.tree_for(event.source_ref.unit_key)
    found = tree.nodes.select do |candidate|
      candidate_name = candidate.kind.symbol_literal? ? candidate.value : candidate.name
      if candidate.kind.call_with_block? && candidate.children.size == 2
        candidate_name = tree.resolve(candidate.children.first).name
      end
      candidate.kind == kind && (!name || candidate_name == name) &&
        candidate.span.start_byte >= event.span.start_byte && candidate.span.end_byte <= event.span.end_byte
    end.sort_by(&.span.start_byte).first
    raise "#{kind} #{name} was not found in #{event.name}" unless found
    @sources.handle(event.source_ref.unit_key, tree, found.ref)
  end
end

private def with_selector_context(source : String, target : String, extension : String = ".cr", &block : ProjectSelectorRefinementSpecContext ->) : Nil
  context = ProjectSelectorRefinementSpecContext.new(source, target, extension)
  begin
    yield context
  ensure
    context.source_workspace.remove
    context.pin_workspace.remove
  end
end

private def selector_result(context : ProjectSelectorRefinementSpecContext, name : String) : AdamasV2::ProjectSelectorResult
  AdamasV2::ProjectSelectorRefinement.check(context.sources, context.declaration_for(name), context.environment)
end

private def selector_checked(context : ProjectSelectorRefinementSpecContext, name : String) : AdamasV2::ProjectSelectorChecked
  result = selector_result(context, name)
  result.should be_a(AdamasV2::ProjectSelectorChecked)
  result.as(AdamasV2::ProjectSelectorChecked)
end

private def selector_refused(context : ProjectSelectorRefinementSpecContext, name : String) : AdamasV2::ProjectSelectorRefused
  result = selector_result(context, name)
  result.should be_a(AdamasV2::ProjectSelectorRefused)
  result.as(AdamasV2::ProjectSelectorRefused)
end

private def selector_names(slots : Array(AdamasV2::ProjectNominalSlotView)) : Array(String)
  slots.map(&.name)
end

private MASK_SOURCE = <<-CR
  struct Bird
    def fly : ::Bool; true; end
    def land : ::Bool; true; end
  end
  struct Boat; def land : ::Bool; true; end; end
  struct Stone
  end
  def classify(value : Bird | Boat | Stone) : ::Bool
    value.responds_to?(:fly)
  end
  def or_call(value : Bird | Boat | Stone) : ::Bool
    if value.responds_to?(:fly) || value.responds_to?(:land)
      value.land
    else
      false
    end
  end
  def not_dispatch(value : Bird | Boat) : ::Bool
    if !value.responds_to?(:fly)
      value.land
    else
      value.fly
    end
  end
  CR

private ALL_OF_SOURCE = <<-ADM
  struct Both
    def fly(height : ::Int32) : ::Bool; true; end
    def land(place : ::Int32) : ::Bool; true; end
  end
  struct Flyer
    def fly(height : ::Int32) : ::Bool; true; end
  end
  struct Lander
    def land(place : ::Int32) : ::Bool; true; end
  end
  struct Pebble
  end
  def all_of(value : Both | Flyer | Lander | Pebble) : ::Bool
    if value.responds_to? [:fly, :land]
      value.fly(1_i32)
      value.land(1_i32)
    else
      if value.responds_to?(:fly)
        value.fly(1_i32)
      else
        if value.responds_to?(:land)
          value.land(1_i32)
        else
          false
        end
      end
    end
  end
  def reassigned(value : Both | Flyer | Lander | Pebble, replacement : Both | Flyer | Lander | Pebble) : ::Bool
    if value.responds_to? [:fly, :land]
      value = replacement
      if value.responds_to? [:fly, :land]
        value.fly(1_i32)
        value.land(1_i32)
      else
        false
      end
    else
      false
    end
  end
  def duplicate(value : Both | Flyer | Lander | Pebble) : ::Bool
    value.responds_to? [:fly, :fly, :land]
  end
  def singleton_list(value : Both | Flyer | Lander | Pebble) : ::Bool
    value.responds_to? [:fly]
  end
  def inapplicable_all_of(value : Both | Flyer | Lander | Pebble) : ::Bool
    if value.responds_to? [:fly, :land]
      value.fly
    else
      false
    end
  end
  def reserved_list(value : Both) : ::Bool
    value.responds_to? [:fly, :to_s]
  end
  ADM

describe AdamasV2::ProjectSelectorRefinement do
  it "partitions both, one, and neither types with complementary masks" do
    with_selector_context(MASK_SOURCE, "classify") do |context|
      checked = selector_checked(context, "classify")
      checked.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
      checked.predicates.map(&.selector).should eq(["fly"])
      checked.predicates.first.selectors.should eq(["fly"])
      checked.predicates.first.binding.should eq("value")
      selector_names(checked.predicates.first.when_true).should eq(["Bird"])
      selector_names(checked.predicates.first.when_false).should eq(["Boat", "Stone"])
      original = checked.predicates.first
      legacy = AdamasV2::ProjectSelectorPredicate.new(
        original.source, "fly", original.binding, original.when_true, original.when_false
      )
      legacy.selector.should eq("fly")
      legacy.selectors.should eq(["fly"])
      or_checked = selector_checked(context, "or_call")
      or_checked.predicates.map(&.selector).should eq(["fly", "land"])
      selector_names(or_checked.predicates[1].when_true).should eq(["Boat"])
      selector_names(or_checked.predicates[1].when_false).should eq(["Stone"])
      or_checked.calls.size.should eq(1)
      selector_names(or_checked.calls.first.alternatives).should eq(["Bird", "Boat"])
      not_checked = selector_checked(context, "not_dispatch")
      not_checked.predicates.map(&.selector).should eq(["fly"])
      selector_names(not_checked.predicates.first.when_true).should eq(["Bird"])
      selector_names(not_checked.predicates.first.when_false).should eq(["Boat"])
      not_checked.calls.size.should eq(2)
      selector_names(not_checked.calls[0].alternatives).should eq(["Boat"])
      selector_names(not_checked.calls[1].alternatives).should eq(["Bird"])
    end
  end

  it "uses all-of list semantics, preserves list order and duplicates, and refreshes reassigned unions" do
    with_selector_context(ALL_OF_SOURCE, "all_of", ".adm") do |context|
      checked = selector_checked(context, "all_of")
      checked.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
      checked.predicates.map(&.selectors).should eq([["fly", "land"], ["fly"], ["land"]])
      selector_names(checked.predicates.first.when_true).should eq(["Both"])
      selector_names(checked.predicates.first.when_false).should eq(["Flyer", "Lander", "Pebble"])
      expect_raises(ArgumentError) { checked.predicates.first.selector }

      exposed = checked.predicates.first.selectors
      exposed << "mutated"
      checked.predicates.first.selectors.should eq(["fly", "land"])

      fly_call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "fly")
      land_call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "land")
      selector_names(checked.calls.find { |call| call.source.source_ref == fly_call.source_ref }.not_nil!.alternatives).should eq(["Both"])
      selector_names(checked.calls.find { |call| call.source.source_ref == land_call.source_ref }.not_nil!.alternatives).should eq(["Both"])
      checked.calls.size.should eq(4)
      flyer_calls = checked.calls.select { |call| context.sources.resolve(call.source).name == "fly" }
      flyer_calls.size.should eq(2)
      selector_names(flyer_calls.last.alternatives).should eq(["Flyer"])
      lander_call = checked.calls.find do |call|
        context.sources.resolve(call.source).name == "land" && call.source.source_ref != land_call.source_ref
      end.not_nil!
      selector_names(lander_call.alternatives).should eq(["Lander"])

      reassigned = selector_checked(context, "reassigned")
      reassigned.predicates.map(&.selectors).should eq([["fly", "land"], ["fly", "land"]])
      selector_names(reassigned.predicates[0].when_true).should eq(["Both"])
      selector_names(reassigned.predicates[0].when_false).should eq(["Flyer", "Lander", "Pebble"])
      selector_names(reassigned.predicates[1].when_true).should eq(["Both"])
      selector_names(reassigned.predicates[1].when_false).should eq(["Flyer", "Lander", "Pebble"])
      reassigned.calls.size.should eq(2)
      reassigned.calls.each { |call| selector_names(call.alternatives).should eq(["Both"]) }

      refused = selector_refused(context, "inapplicable_all_of")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::InapplicableCall)
      inapplicable_call = context.node(context.event_for("inapplicable_all_of"), AdamasV2::SyntaxNodeKind::Call, "fly")
      refused.source.not_nil!.source_ref.should eq(inapplicable_call.source_ref)
      refused.alternative.not_nil!.name.should eq("Both")

      duplicate = selector_checked(context, "duplicate")
      duplicate.predicates.first.selectors.should eq(["fly", "fly", "land"])
      selector_names(duplicate.predicates.first.when_true).should eq(["Both"])
      selector_names(duplicate.predicates.first.when_false).should eq(["Flyer", "Lander", "Pebble"])

      singleton = selector_checked(context, "singleton_list")
      singleton.predicates.first.selectors.should eq(["fly"])
      singleton.predicates.first.selector.should eq("fly")
      selector_names(singleton.predicates.first.when_true).should eq(["Both", "Flyer"])
      selector_names(singleton.predicates.first.when_false).should eq(["Lander", "Pebble"])

      refused = selector_refused(context, "reserved_list")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnresolvedSelector)
      reserved = context.node(context.event_for("reserved_list"), AdamasV2::SyntaxNodeKind::SymbolLiteral, "to_s")
      refused.source.not_nil!.source_ref.should eq(reserved.source_ref)
    end
  end

  it "keeps short-circuit selector order and checks a scalar branch call" do
    source = <<-CR
      struct Bird; def fly(height : ::Int32) : ::Bool; true; end; def land(place : ::Int32) : ::Bool; true; end; end
      struct Boat; def land(place : ::Int32) : ::Bool; true; end; end
      def short_circuit(value : Bird | Boat) : ::Bool; if value.responds_to?(:fly) && value.responds_to?(:land); value.fly(1_i32); else; false; end; end
      CR
    with_selector_context(source, "short_circuit") do |context|
      checked = selector_checked(context, "short_circuit")
      checked.predicates.map(&.selector).should eq(["fly", "land"])
      checked.predicates.map(&.binding).should eq(["value", "value"])
      selector_names(checked.predicates[1].when_true).should eq(["Bird"])
      checked.predicates[1].when_false.should be_empty
      call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "fly")
      checked.calls.any? { |item| item.source.source_ref == call.source_ref }.should be_true
      selector_names(checked.calls.find { |item| item.source.source_ref == call.source_ref }.not_nil!.alternatives).should eq(["Bird"])
      checked.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
    end
  end

  it "uses contextual word logic with the same true and false receiver masks as symbolic logic" do
    source = <<-ADM
      struct Both
        def fly(height : ::Int32) : ::Bool; true; end
        def land(place : ::Int32) : ::Bool; true; end
      end
      struct Flyer
        def fly(height : ::Int32) : ::Bool; true; end
      end
      struct Lander
        def land(place : ::Int32) : ::Bool; true; end
      end
      struct Pebble
      end
      def word_logic(value : Both | Flyer | Lander | Pebble) : ::Bool
        value.responds_to?(:fly) and value.fly(7_i32) or value.responds_to?(:land) and value.land(7_i32)
      end
      def symbolic_logic(value : Both | Flyer | Lander | Pebble) : ::Bool
        value.responds_to?(:fly) && value.fly(7_i32) || value.responds_to?(:land) && value.land(7_i32)
      end
      def word_or_rhs(value : Flyer | Lander) : ::Bool
        value.responds_to?(:fly) or value.land(7_i32)
      end
      def symbolic_or_rhs(value : Flyer | Lander) : ::Bool
        value.responds_to?(:fly) || value.land(7_i32)
      end
      ADM
    with_selector_context(source, "word_logic", ".adm") do |context|
      word_logic = selector_checked(context, "word_logic")
      word_logic.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
      word_logic.predicates.map(&.selector).should eq(["fly", "land"])
      selector_names(word_logic.predicates[0].when_true).should eq(["Both", "Flyer"])
      selector_names(word_logic.predicates[0].when_false).should eq(["Lander", "Pebble"])
      selector_names(word_logic.predicates[1].when_true).should eq(["Lander", "Both"])
      selector_names(word_logic.predicates[1].when_false).should eq(["Pebble", "Flyer"])
      word_fly_call = context.node(context.event_for("word_logic"), AdamasV2::SyntaxNodeKind::Call, "fly")
      word_land_call = context.node(context.event_for("word_logic"), AdamasV2::SyntaxNodeKind::Call, "land")
      word_logic.calls.size.should eq(2)
      word_fly_observation = word_logic.calls.find { |item| item.source.source_ref == word_fly_call.source_ref }.not_nil!
      selector_names(word_fly_observation.alternatives).should eq(["Both", "Flyer"])
      word_land_observation = word_logic.calls.find { |item| item.source.source_ref == word_land_call.source_ref }.not_nil!
      selector_names(word_land_observation.alternatives).should eq(["Lander", "Both"])

      symbolic_logic = selector_checked(context, "symbolic_logic")
      symbolic_logic.predicates.map(&.selector).should eq(word_logic.predicates.map(&.selector))
      word_logic.predicates.each_with_index do |predicate, index|
        selector_names(symbolic_logic.predicates[index].when_true).should eq(selector_names(predicate.when_true))
        selector_names(symbolic_logic.predicates[index].when_false).should eq(selector_names(predicate.when_false))
      end
      symbolic_logic.calls.map { |call| selector_names(call.alternatives) }.should eq(
        word_logic.calls.map { |call| selector_names(call.alternatives) }
      )

      word_or = selector_checked(context, "word_or_rhs")
      word_or.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
      word_or.predicates.map(&.selector).should eq(["fly"])
      selector_names(word_or.predicates.first.when_true).should eq(["Flyer"])
      selector_names(word_or.predicates.first.when_false).should eq(["Lander"])
      word_or_call = context.node(context.event_for("word_or_rhs"), AdamasV2::SyntaxNodeKind::Call, "land")
      word_or.calls.size.should eq(1)
      word_or.calls.first.source.source_ref.should eq(word_or_call.source_ref)
      selector_names(word_or.calls.first.alternatives).should eq(["Lander"])

      symbolic_or = selector_checked(context, "symbolic_or_rhs")
      symbolic_or.predicates.map(&.selector).should eq(word_or.predicates.map(&.selector))
      selector_names(symbolic_or.predicates.first.when_true).should eq(selector_names(word_or.predicates.first.when_true))
      selector_names(symbolic_or.predicates.first.when_false).should eq(selector_names(word_or.predicates.first.when_false))
      selector_names(symbolic_or.calls.first.alternatives).should eq(selector_names(word_or.calls.first.alternatives))
    end
  end

  it "reports the actual call and failing union arm for type and arity mismatch" do
    source = <<-CR
      struct Bird
        def fly(height : ::Int32) : ::Bool; true; end
      end
      struct Boat
        def fly(height : ::Bool) : ::Bool; true; end
      end
      struct WideBird
        def fly(height : ::Int32) : ::Bool; true; end
      end
      struct WideBoat
        def fly(first : ::Int32, second : ::Int32) : ::Bool; true; end
      end
      struct Unknown
        def pilot : ::Bool; true; end
        def pilot(value : ::Int32); true; end
      end
      def type_mismatch(value : Bird | Boat) : ::Bool
        if value.responds_to?(:fly); value.fly(1_i32); else; false; end
      end
      def arity_mismatch(value : WideBird | WideBoat) : ::Bool
        if value.responds_to?(:fly); value.fly(1_i32); else; false; end
      end
      def incomplete(value : Unknown) : ::Bool
        value.pilot
      end
      def result_mismatch(value : Bird) : ::Bool
        1_i32
      end
      CR
    with_selector_context(source, "type_mismatch") do |context|
      {"type_mismatch", "Boat", "arity_mismatch", "WideBoat", "incomplete", "Unknown"}.each_slice(2) do |pair|
        target, arm = pair[0].as(String), pair[1].as(String)
        refused = selector_refused(context, target)
        refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::InapplicableCall)
        call_name = target == "incomplete" ? "pilot" : "fly"
        call = context.node(context.event_for(target), AdamasV2::SyntaxNodeKind::Call, call_name)
        refused.source.not_nil!.source_ref.should eq(call.source_ref)
        refused.alternative.not_nil!.name.should eq(arm)
      end
      refused = selector_refused(context, "result_mismatch")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::ResultMismatch)
      body = context.node(context.event_for("result_mismatch"), AdamasV2::SyntaxNodeKind::FunctionBody)
      refused.source.not_nil!.source_ref.should eq(body.source_ref)
    end
  end

  it "binds a getter once but refuses a repeated getter receiver" do
    source = <<-CR
      struct Bird; def fly : ::Bool; true; end; end
      struct Boat
      end
      struct Hangar
        def current : ::Bird | ::Boat; Bird.new; end
      end
      def bound_once(hangar : Hangar) : ::Bool; value = hangar.current; if value.responds_to?(:fly); value.fly; else; false; end; end
      def repeated(hangar : Hangar) : ::Bool; if hangar.current.responds_to?(:fly); true; else; false; end; end
      CR
    with_selector_context(source, "bound_once") do |context|
      checked = selector_checked(context, "bound_once")
      checked.predicates.map(&.selector).should eq(["fly"])
      checked.predicates.first.binding.should eq("value")
      selector_names(checked.predicates.first.when_true).should eq(["Bird"])
      selector_names(checked.predicates.first.when_false).should eq(["Boat"])
      fly_call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "fly")
      selector_names(checked.calls.find { |item| item.source.source_ref == fly_call.source_ref }.not_nil!.alternatives).should eq(["Bird"])
      refused = selector_refused(context, "repeated")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnstableReceiver)
      getter = context.node(context.event_for("repeated"), AdamasV2::SyntaxNodeKind::Call, "current")
      refused.source.not_nil!.source_ref.should eq(getter.source_ref)
    end
  end

  it "restores the wider receiver after reassignment and rejects a captured writer" do
    source = <<-CR
      struct Bird; def fly(height : ::Int32) : ::Bool; true; end; end
      struct Boat
      end
      def reassigned(value : Bird | Boat, replacement : Bird | Boat) : ::Bool; if value.responds_to?(:fly); value = replacement; if value.responds_to?(:fly); value.fly(1_i32); else; false; end; else; false; end; end
      def captured_writer(value : Bird | Boat, replacement : Bird | Boat) : ::Bool
        if value.responds_to?(:fly); writer do; value = replacement; true; end; value.fly(1_i32); else; false; end
      end
      CR
    with_selector_context(source, "reassigned") do |context|
      checked = selector_checked(context, "reassigned")
      checked.predicates.map(&.selector).should eq(["fly", "fly"])
      selector_names(checked.predicates[0].when_true).should eq(["Bird"])
      selector_names(checked.predicates[1].when_true).should eq(["Bird"])
      selector_names(checked.predicates[1].when_false).should eq(["Boat"])
      fly_call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "fly")
      selector_names(checked.calls.find { |item| item.source.source_ref == fly_call.source_ref }.not_nil!.alternatives).should eq(["Bird"])
      refused = selector_refused(context, "captured_writer")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedBody)
      block = context.node(context.event_for("captured_writer"), AdamasV2::SyntaxNodeKind::CallWithBlock, "writer")
      refused.source.not_nil!.source_ref.should eq(block.source_ref)
    end
  end

  it "separates private existence from external visibility and guards inherited names" do
    source = <<-CR
      struct Bird; private def secret : ::Bool; true; end; end
      struct Boat
      end
      def private_predicate(value : Bird | Boat) : ::Bool; if value.responds_to?(:secret); true; else; false; end; end
      def private_call(value : Bird | Boat) : ::Bool
        if value.responds_to?(:secret)
          value.secret
        else
          false
        end
      end
      def inherited_name(value : Bird | Boat) : ::Bool; if value.responds_to?(:to_s); true; else; false; end; end
      CR
    with_selector_context(source, "private_predicate") do |context|
      checked = selector_checked(context, "private_predicate")
      selector_names(checked.predicates.first.when_true).should eq(["Bird"])
      selector_names(checked.predicates.first.when_false).should eq(["Boat"])
      refused = selector_refused(context, "private_call")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::InapplicableCall)
      call = context.node(context.event_for("private_call"), AdamasV2::SyntaxNodeKind::Call, "secret")
      refused.source.not_nil!.source_ref.should eq(call.source_ref)
      refused.alternative.not_nil!.name.should eq("Bird")
      refused = selector_refused(context, "inherited_name")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnresolvedSelector)
      predicate = context.node(context.event_for("inherited_name"), AdamasV2::SyntaxNodeKind::RespondsToPredicate)
      refused.source.not_nil!.source_ref.should eq(predicate.source_ref)
    end
  end

  it "preserves a lexical scalar call without a block and refuses capture" do
    source = <<-CR
      struct Pilot; def pilot(value : ::Int32) : ::Bool; true; end; end
      def direct(pilot : Pilot, scalar : ::Int32) : ::Bool; pilot.pilot(scalar); end
      def captured(pilot : Pilot, scalar : ::Int32) : ::Bool
        invoke do; pilot.pilot(scalar); end
      end
      CR
    with_selector_context(source, "direct") do |context|
      checked = selector_checked(context, "direct")
      checked.calls.size.should eq(1)
      call = context.node(context.event, AdamasV2::SyntaxNodeKind::Call, "pilot")
      checked.calls.first.source.source_ref.should eq(call.source_ref)
      selector_names(checked.calls.first.alternatives).should eq(["Pilot"])
      checked.result_type.should eq(AdamasV2::ProjectHirPrimitiveType::Bool)
      refused = selector_refused(context, "captured")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedBody)
      block = context.node(context.event_for("captured"), AdamasV2::SyntaxNodeKind::CallWithBlock, "invoke")
      refused.source.not_nil!.source_ref.should eq(block.source_ref)
    end
  end

  it "rejects class declarations and handles from another snapshot" do
    source = <<-CR
      struct Bird; def fly : ::Bool; true; end; end
      class Parent
      end
      def target(value : Bird) : ::Bool; value.fly; end
      CR
    with_selector_context(source, "target") do |context|
      result = AdamasV2::ProjectSelectorRefinement.check(context.sources, context.declaration_for("Parent"), context.environment)
      result.should be_a(AdamasV2::ProjectSelectorRefused)
      result.as(AdamasV2::ProjectSelectorRefused).code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedSource)
      other = ProjectSelectorRefinementSpecContext.new(source, "target")
      begin
        foreign = AdamasV2::ProjectSelectorRefinement.check(context.sources, other.declaration, context.environment)
        foreign.as(AdamasV2::ProjectSelectorRefused).code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedSource)
        stale = AdamasV2::ProjectSelectorRefinement.check(other.sources, context.declaration, other.environment)
        stale.as(AdamasV2::ProjectSelectorRefused).code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedSource)
      ensure
        other.source_workspace.remove
        other.pin_workspace.remove
      end
    end
  end

  it "refuses declaration-time calls that can generate methods" do
    source = <<-CR
      struct Plain
      end
      record Plain, value : ::Int32
      struct Bird
      end
      def target(value : Plain | Bird) : ::Bool; if value.responds_to?(:copy_with); true; else; false; end; end
      CR
    with_selector_context(source, "target") do |context|
      refused = selector_refused(context, "target")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedSource)
    end

    conditional = source.sub("record Plain, value : ::Int32", "if true\n  record Plain, value : ::Int32\nend")
    with_selector_context(conditional, "target") do |context|
      context.inventory.coverage_state.complete?.should be_true
      refused = selector_refused(context, "target")
      refused.code.should eq(AdamasV2::ProjectSelectorRefusalCode::UnsupportedSource)
    end
  end
end
