require "./explanation"

module AdamasV2
  # The program is minted only from the sealed Adamas source graph.
  # Neither task entry points nor C expressions are supplied by callers.
  private class SchedulerProgram
    record Local, slot : Int32, kind : Kind, owner : Frame? = nil,
      capacity : HeapCapacity? = nil, launch : HeapLaunch? = nil, loan : OwnerPlace? = nil, backing : Int32? = nil
    record Value, words : Array(String), kind : Kind, descriptor_slot : Int32? = nil, launch : HeapLaunch? = nil,
      owner_slots : Array(Int32)? = nil, backing : Int32? = nil do
      def initialize(code : String, @kind : Kind, @descriptor_slot : Int32? = nil)
        @words = [code]
      end

      def code : String
        @words.first
      end
    end
    record Worker, tree : SyntaxTree, node : SyntaxNode, params : Array(Tuple(String, Kind)), entry : Int32, task : Kind do
      def async? : Bool
        tree.adamas_async_worker?(node.name)
      end
    end

    private record AwaitTarget, slot : Int32, exits : Array(Int32)
    private record TaskScope, base : Int32, tail : Bool, exits : Array(Int32), owners : OwnerJoin

    # A spawn copies the parent's scalar slots. Channels and tasks are
    # scope-bound handles. A captured descriptor moves exactly once.
    private class Frame
      property locals : Hash(String, Local)
      property slots : Int32
      property used = Set(Int32).new
      property moved = Set(Int32).new
      property depth = 0
      property? typed_result = false
      property result_type = Kind::Int
      property read_buffer : String?
      property record_position : RecordPosition?
      property record_loop : NamedTuple(source: Int32, scopes: Int32)?
      property? uses_owned_buffer = false
      getter owners = [] of OwnedRegion
      property heap : HeapBody?
      property helper_return : HelperReturn?
      property failure : Kind?
      property await_target : AwaitTarget?
      property scopes = [] of TaskScope
      property loop_scopes = 0
      property loop_head : Int32? = nil
      property breaks = [] of Int32

      def initialize(@locals = {} of String => Local, @slots = 0)
      end
    end

    getter name : String?
    getter params = [] of Tuple(String, Kind)
    getter span : SourceSpan
    getter cases = [] of String

    record PrefixBound, index : Int32, bound : Int32
    record PrefixRead, index : Int32, dst : Int32
    record PrefixAdvance, index : Int32
    record PrefixIncrement, index : Int32, dst : Int32
    alias PrefixFact = PrefixBound | PrefixRead | PrefixAdvance | PrefixIncrement

    # These edges are also eligible for speculative execution. They may
    # change only pc, frame words and the first checked error/detail. Reads
    # are confined to the frame and its stable, initialized buffer prefix.
    # All other cases return to the full scheduler by default.
    # Keep destinations with the lowered case, including across an
    # await-elision rebuild. Only linear actions can fall through in
    # the ordinary solo dispatcher.
    record LocalEdge, target : Int32, action : String, alternate : Int32? = nil,
      linear : Bool = false, checked : Bool = true, writes : UInt64 = 0_u64, pinned : UInt64 = 0_u64, prefix : PrefixFact? = nil,
      entry_test : String? = nil

    protected getter local_edges = {} of Int32 => LocalEdge
    getter? no_alloc : Bool = false
    getter? replay : Bool = false
    @borrowed_input = false
    # An offset belongs to one exact declaration (nil for the root).
    # Anonymous blocks inherit it. Private names may repeat across files.
    private alias Descriptor = Tuple(NodeRef?, Int32)
    @worker_ref : NodeRef?
    @access = {} of Descriptor => Int32
    @sources = Hash(Descriptor, Array(Descriptor)).new { |h, k| h[k] = [] of Descriptor }
    @has_scope = false
    @has_spawn = false
    @has_loop = false
    @has_failure = false
    @has_race = false
    @has_settlement = false
    @has_completions = false
    @has_continuation = false
    @has_io = false
    @has_timer = false
    @has_mux = false
    @has_mux_io = false
    @has_read = false
    @has_read_buffer = false
    @has_owned_buffer = false
    @owner_slots = 1
    @has_exact_read = false
    @has_record_read = false
    @has_csv = false
    @has_fragments = false
    @has_write_all = false
    @has_write = false
    @root_tree : SyntaxTree
    @frame = Frame.new

    def self.lower?(origins : ProjectSourceOrigins, *, replay : Bool = false, profile : Bool = false, explain : Bool = false, freestanding : Bool = false) : self?
      tree = origins.root_origin.tree
      return unless tree.language_profile.experimental_adamas?
      if freestanding
        # The whole-project promise can also be triggered by a worker or
        # an import. Require the public ABI to carry its own contract.
        entry = tree.root_c_exports.first?
        signature = entry.try { |node| tree.resolve(node.children.first) if node.child_count > 0 }
        unless entry && signature && signature.child_count > 0 && tree.resolve(signature.children.last).kind.no_alloc_restriction?
          raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
            "freestanding requires a named fun with explicit no alloc", entry.try(&.span) || tree.resolve(tree.root).span)
        end
      end
      # Even a leaf integer export uses the checked invocation ABI on bare ELF.
      scheduled = freestanding || scheduled?(origins)
      values = value_modules?(origins) || (origins.adamas_modules? && borrowed_module_entry?(tree))
      return unless scheduled || values
      modules = origins if origins.origin_count > 1 || values
      if modules && profile
        raise NativeBackendAbort.new(NativeDiagnosticCode::UnsupportedSyntax,
          "scheduler profile maps source lines in one file only", tree.resolve(tree.root).span)
      end
      program = new(tree, replay, profile: profile)
      program.facts = LoweringFacts.new(origins) if explain
      program.lower(modules, values, !scheduled || borrowed_module_entry?(tree))
      program
    end

    # A decoder need not declare a record or a failure type to borrow.
    # Leave the scalar UInt32 and frame output ABIs on their own path.
    protected def self.borrowed_module_entry?(tree : SyntaxTree) : Bool
      entry = tree.root_c_exports.first?
      return false unless entry && entry.child_count > 0
      signature = tree.resolve(entry.children.first)
      items = signature.children.map { |ref| tree.resolve(ref) }
      items.pop if items.last?.try(&.kind.no_alloc_restriction?)
      return false unless items.size >= 2 && path?(tree, items.last, "Int32")
      first = items.first
      first.kind.parameter? && first.child_count == 1 && path?(tree, tree.resolve(first.children.first), "BorrowedBytes")
    end

    private CONVERSION_NAMES = {"format", "format_into", "parse_int", "parse_float"}

    private def self.scheduled?(origins : ProjectSourceOrigins) : Bool
      tree = origins.root_origin.tree
      return true if tree.first_async_worker_span
      nodes = tree.nodes
      declared = Set(String).new
      buffer_declared = false
      conversion_call = false
      nodes.each do |decl|
        conversion_call ||= decl.kind.call? && decl.name.in?(CONVERSION_NAMES)
        if type_declaration?(decl) && decl.child_count > 0 && path?(tree, tree.resolve(decl.children.first), "ByteBuffer")
          buffer_declared = true
        end
        next unless decl.kind.function_def? || decl.kind.method_def?
        declared << decl.name.not_nil!
      end
      # A direct import can bind a plain scalar call before the scheduler
      # is selected. Preserve its C ABI. Private and indirect names do not
      # shadow the built-ins in the root.
      if conversion_call && origins.adamas_modules?
        origins.origins.each do |unit|
          next if unit.tree.same?(tree) || !unit.tree.has_module_exports?
          unit.tree.nodes.each do |decl|
            next unless decl.name.in?(CONVERSION_NAMES) && (decl.kind.function_def? || decl.kind.method_def?)
            declared << decl.name.not_nil! if origins.admits_call?(origins.root_origin, unit.ref(decl.ref), unit)
          end
        end
      end
      nodes.any? do |node|
        if node.kind.call_with_block?
          call = tree.resolve(node.children.first)
          next true if byte_iteration?(tree, call)
          next true if !declared.includes?("scope") && scope_call?(call)
          next true if call.name == "listen" && !declared.includes?("listen") && call.child_count == 0 &&
                       call.call_form.in?(CallForm::Implicit, CallForm::ParenthesizedDirect)
        end
        # A C export named copy or encode does not shadow a method on
        # its receiver. Avoid rerouting ordinary getters with those names.
        if ((node.kind.case? && node.value == "match") || node.kind.try_propagation?) &&
           node.child_count > 0 && !tree.root_c_exports.empty?
          operand = tree.resolve(node.children.first)
          while operand.kind.expressions_paren? && operand.child_count == 1
            operand = tree.resolve(operand.children.first)
          end
          next true if buffer_pair_call?(operand)
        end
        next false unless node.kind.call?
        case node.name
        when "spawn", "yield_now", "sleep_ms"
          node.call_form.in?(CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect) &&
            !declared.includes?(node.name)
        when "await"
          next false unless node.child_count == 1 && !declared.includes?("await") && !tree.root_c_exports.empty? &&
                            node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
          buffer_transfer_call?(tree.resolve(node.children.first))
        when .in?(CONVERSION_NAMES)
          !declared.includes?(node.name) && node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
        when "split", "lines"
          node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) && borrowed_module_entry?(tree)
        when "encode_into", "copy_into"
          # Also diagnose an unobserved replacement in a plain export.
          node.child_count > 1 && !tree.root_c_exports.empty? && !declared.includes?(node.name) && buffer_pair_call?(node)
        when "await_bytes", "await_write"
          node.child_count == (node.name == "await_bytes" ? 2 : 3) && node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
            !tree.root_c_exports.empty? && !declared.includes?(node.name)
        when "new"
          next false if node.child_count == 0
          type = tree.resolve(node.children.first)
          next true if !buffer_declared && !tree.root_c_exports.empty? && path?(tree, type, "ByteBuffer")
          type.kind.generic_application? && type.child_count > 0 && path?(tree, tree.resolve(type.children.first), "Channel")
        else
          false
        end
      end
    end

    def self.scope_call?(call : SyntaxNode) : Bool
      call.kind.call? && call.name == "scope" && call.child_count == 0 &&
        call.call_form.in?(CallForm::Implicit, CallForm::ParenthesizedDirect)
    end

    def self.path?(tree : SyntaxTree, node : SyntaxNode, name : String) : Bool
      node.kind.path? && !node.path_is_absolute && node.child_count == 1 && tree.resolve(node.children.first).name == name
    end

    protected getter profile_offsets : Hash(Int32, Int64)?

    protected def initialize(@tree : SyntaxTree, @replay : Bool, @elision : AwaitElision? = nil, *, profile = false)
      @root_tree = @tree
      @profile_offsets = {} of Int32 => Int64 if profile
      @span = @tree.resolve(@tree.root).span
    end

    protected def lower(modules : ProjectSourceOrigins? = nil, @module_values = false, synchronous_entry = false) : Nil
      root = @tree.resolve(@tree.root)
      # Module programs always use the whole-run IR and object proof,
      # including when the only authored promise lives in a dependency.
      @no_alloc = !!modules || @tree.nodes.any?(&.kind.no_alloc_restriction?)
      @heap_analysis = HeapAnalysis.new(@tree) if @facts && !@no_alloc
      statements = sequence(root)
      if modules
        register_project_types(modules)
      else
        collect_declarations(statements)
        resolve_declarations
      end
      statements.reject! { |node| self.class.type_declaration?(node) }
      exports = @tree.root_c_exports
      reject(exports[1], "a scheduled program supports one root fun") if exports.size > 1
      export = exports.first?
      if synchronous_entry && export
        # This ABI lends one initialized byte range to a synchronous
        # invocation. No task or descriptor can outlive or refill the view.
        unless self.class.borrowed_module_entry?(@tree) && builtin_byte_type?("BorrowedBytes")
          reject(export, "a synchronous value module requires a top-level expression, a scheduled C entry or BorrowedBytes returning Int32 no alloc. The direct UInt32 byte ABI is single-file only")
        end
        unless children(children(export).first).last.kind.no_alloc_restriction?
          reject(export, "a borrowed byte entry requires explicit no alloc")
        end
        reject(export, "a borrowed byte entry cannot use scheduler replay") if replay?
        @borrowed_input = @has_read_buffer = true
      end
      body = [] of SyntaxNode
      reserve # Stable entry zero, even with named workers.
      statements.each do |node|
        next if modules && node.kind.require?
        unless node.kind.function_def? || node.kind.method_def?
          reject(node, "a scheduled export admits only worker definitions at file scope") if export
          body << node
          next
        end
        name = node.name.not_nil!
        reject(node, "duplicate or reserved scheduled function '#{name}'") if callable_named?(name) || name.in?("spawn", "yield_now", "sleep_ms")
        if export && node.ref == export.ref
          unless name.matches?(/\A[A-Za-z][A-Za-z0-9_]*\z/) && name != "main" && name.downcase != "ad" && !name.starts_with?("ad_")
            reject(node, "a scheduled export requires a C identifier outside main and the ad_ runtime namespace")
          end
          @name = name
          @span = node.name_span || node.span
          @params = signature(node, true).first
          body = function_body(node)
        else
          params, task = signature(node, false)
          if @tree.adamas_async_worker?(name)
            register_worker(node, name, params, task)
          elsif synchronous_entry || (@module_values && @tree.module_export?(node)) || params.any? { |_, kind| kind == Kind::ByteSlice }
            register_sync_helper(node, name, params, task)
          else
            reject(node, "a scheduled worker cannot be a module export") if @tree.module_export?(node)
            register_worker(node, name, params, task)
          end
        end
      end
      register_module_callables(modules) if modules
      @frame = frame_for(@params, export)
      if @borrowed_input
        reject(root, "a borrowed byte entry cannot import async workers") unless @worker_definitions.empty?
        @frame.pinned_pool = true
        body.each { |statement| check_helper_body(statement) }
      end
      jump(0, @cases.size)
      statements(body, true, export || root)
      @worker_definitions.each do |worker|
        next if worker.entry < 0
        @worker_ref = worker.node.ref
        @storage.worker(worker.node.ref)
        in_source_tree(worker.tree) do
          @frame = frame_for(worker.params, worker.node)
          @frame.failure = worker.task.failure
          @frame.result_type = worker.task.result_type
          jump(worker.entry, @cases.size)
          statements(function_body(worker.node), true, worker.node)
        end
      end
      @worker_ref = nil
      check_unused_sync_helpers
      propagate_access
      if !@elision && !replay? && no_alloc? && @sync_helpers.empty? && @worker_definitions.any?(&.async?)
        elide_awaits(body, export, modules, synchronous_entry)
      end
      if replay?
        reject(root, "scheduler replay requires a named no alloc export") unless export && no_alloc?
        @name = "#{@name}_replay"
      elsif @profile_offsets && export && no_alloc?
        @name = "#{@name}_profile"
      end
    end

    # Propagate both access bits back to each caller before any host slot
    # can be consumed. At most two additions per descriptor, even on cycles.
    private def propagate_access : Nil
      work = @access.keys
      while target = work.pop?
        next unless sources = @sources[target]?
        sources.each do |source|
          previous = @access[source]? || 0
          combined = previous | @access[target]
          if combined != previous
            @access[source] = combined
            work << source
          end
        end
      end
    end

    private def signature(node : SyntaxNode, exported : Bool) : Tuple(Array(Tuple(String, Kind)), Kind)
      parts = children(node)
      plain = parts.size == 2 && parts.first.kind.function_signature? && parts.last.kind.function_body?
      fallible = !exported && parts.size == 2 && parts.first.kind.method_signature? && parts.last.kind.method_body? &&
                 !node.visibility && !node.is_abstract
      reject(node, "scheduled functions require a plain signature or a fallible worker") unless plain || fallible
      items = children(parts.first)
      if items.last?.try(&.kind.no_alloc_restriction?)
        items.pop
      elsif exported && replay?
        reject(node, "scheduler replay requires a named no alloc export")
      elsif exported && @profile_offsets
        reject(node, "scheduler profile requires a named no alloc export")
      end
      task = Kind::Task
      if fallible
        marker = items.pop?
        reject(node, "expected a scheduled worker with a fails clause") unless marker && marker.kind.failure_restriction?
        task = worker_task(marker)
      end
      result = items.pop?
      reject(node, "scheduled functions must return Int32") unless result && (!exported || path?(result, "Int32"))
      task = with_result(result, task, resolve_type(result)) unless exported
      names = Set(String).new
      params = items.map do |param|
        expected = fallible ? param.kind.method_parameter? : param.kind.parameter?
        unless expected && param.child_count == 1 && !param.external_parameter_name && (name = param.name) && names.add?(name)
          reject(param, "expected a unique, typed scheduled function parameter")
        end
        type = children(param).first
        kind = if exported && @borrowed_input
                 if names.size == 1
                   Kind::ByteSlice
                 else
                   reject(type, "only Int32 parameters may follow BorrowedBytes") unless path?(type, "Int32")
                   Kind::Int
                 end
               elsif path?(type, "BorrowedInt32")
                 @has_io = true
                 Kind::Descriptor
               elsif !exported && path?(type, "ByteBuffer") && builtin_byte_type?("ByteBuffer")
                 unproven(type, "an owned buffer requires an allocating invocation") if no_alloc?
                 @has_read_buffer = @has_owned_buffer = true
                 Kind::OwnedBytes
               elsif !exported && byte_slice_type?(type)
                 Kind::ByteSlice
               elsif exported
                 reject(type, "scheduled exports accept Int32 or BorrowedInt32") unless path?(type, "Int32")
                 Kind::Int
               else
                 resolve_type(type, allow_owner: true)
               end
        {name, kind}
      end
      if params.count { |_, kind| kind.owns_buffer? } > 1
        reject(node, "a worker may take only one owned buffer")
      end
      {params, task}
    end

    private def frame_for(params : Array(Tuple(String, Kind)), declaration : SyntaxNode?) : Frame
      @frame = Frame.new
      @frame.typed_result = true if declaration
      if analysis = @heap_analysis
        @frame.heap = @worker_ref.try { |ref| analysis.body(ref) } || analysis.root
      end
      params.each_with_index do |(name, kind), index|
        slot = allocate(declaration || @tree.resolve(@tree.root), kind)
        if kind.owns_buffer?
          @has_read_buffer = @has_owned_buffer = true
          @frame.uses_owned_buffer = true
          kind.owner_offsets.each_with_index do |offset, id|
            add_owner(id, name, offset)
            @frame.heap.try { |heap| heap.owners[id] = HeapCapacity.new(incoming: id) }
          end
        end
        capacity = if kind == Kind::Int && @heap_analysis.try(&.writes[{@worker_ref, name}]) == 0
                     HeapCapacity.new(parameter: index)
                   end
        @frame.locals[name] = Local.new(slot, kind, kind == Kind::ByteSlice || kind.owns_buffer? ? @frame : nil, capacity)
      end
      @frame
    end

    private def function_body(node : SyntaxNode) : Array(SyntaxNode)
      children(children(node).last).flat_map { |part| sequence(part) }
    end

    private def sequence(node : SyntaxNode) : Array(SyntaxNode)
      node.kind.expressions? ? children(node) : [node]
    end

    private def children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map { |ref| @tree.resolve(ref) }
    end

    private def path?(node : SyntaxNode, name : String) : Bool
      self.class.path?(@tree, node, name)
    end

    private def unproven(node : SyntaxNode, message : String) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::NoAllocUnproven,
        "cannot prove no alloc for the scheduled invocation: #{helper_context(message)}", node.span)
    end

    private def reject(node : SyntaxNode, message : String) : NoReturn
      raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidType, helper_context(message), node.span)
    end

    private def allocate(node : SyntaxNode, kind : Kind = Kind::Int) : Int32
      slot = @frame.slots
      if kind.width > 64 - slot
        raise ElisionFallback.new(:FrameLimit, "candidate frame needs #{slot + kind.width} words at this allocation, limit 64") if @elision
        reject(node, "a scheduled task exceeds 64 scalar frame slots")
      end
      @frame.slots += kind.width
      @storage.frame(@frame.slots)
      @facts.try(&.allocated(node, @frame.slots))
      slot
    end

    private def reserve : Int32
      index = @cases.size
      @cases << ""
      index
    end

    # A private action cannot read the published PC or suspend. Render
    # both forms from the same expression, including any branch prefix.
    private def local_case(index : Int32, target : Int32, alternate : Int32? = nil,
                           *, writes : UInt64, linear = false, checked = true, pinned = 0_u64, prefix : PrefixFact? = nil,
                           entry_test : String? = nil,
                           & : String, Bool -> String) : Nil
      @cases[index] = yield "t->pc", false
      @local_edges[index] = LocalEdge.new(target, yield("pc", true), alternate, linear, checked, writes, pinned, prefix, entry_test)
    end

    private def jump(index : Int32, target : Int32) : Nil
      local_case(index, target, writes: 0_u64, checked: false) { |pc| "#{pc} = #{target};" }
    end

    private def local_branch(index : Int32, test : String, yes : Int32, no : Int32, store : Tuple(Int32, String)? = nil, bound : PrefixBound? = nil) : Nil
      prefix = store ? "t->v[#{store[0]}] = #{store[1]}; " : ""
      writes = store ? 1_u64 << store[0] : 0_u64
      # A lowered condition is a pure expression of constants and frame
      # words. Short-circuit branches first write the word they test, so
      # their predicate is unavailable at entry.
      local_case(index, yes, no, checked: false, writes: writes, prefix: bound, entry_test: store ? nil : test) do |pc|
        "#{prefix}#{pc} = #{test} ? #{yes} : #{no};"
      end
    end

    # Private scalar references always use literal t->v[slot] operands.
    # A range copy bypasses these operands. Keep every word of its
    # destination in the frame, even on an exit from a nested loop.
    private def emit_local(dst : Int32, *, width = 1, checked = true, prefix : PrefixFact? = nil, & : Bool -> String) : Nil
      index = reserve
      writes = (UInt64::MAX >> (64 - width)) << dst
      pinned = width == 1 ? 0_u64 : writes
      local_case(index, index + 1, linear: true, checked: checked, writes: writes, pinned: pinned, prefix: prefix) do |pc, private_step|
        "#{pc} = #{index + 1}; #{yield private_step}"
      end
    end

    # Every step installs its successor before calling a helper. A blocked
    # transfer resumes at the successor, never at the operation itself.
    private def emit(action : String) : Nil
      @cases << "t->pc = #{@cases.size + 1}; #{action}"
    end

    # A normal tail drains inner scopes before publishing the result. The
    # owner's frame remains intact across waits, including temporary words.
    private def finish(value : String | Value) : Nil
      @frame.scopes.size.times { emit("ad_scope_leave(r, t);") }
      complete_worker(value)
    end

    private def task_scope_call?(call : SyntaxNode) : Bool
      self.class.scope_call?(call) && !callable_named?("scope")
    end

    private def listen_call?(call : SyntaxNode) : Bool
      listener_call?(call, "listen") && !callable_named?("listen")
    end

    private def task_scope(block : SyntaxNode, tail : Bool) : Bool
      reject(block, "scope requires a block without parameters") unless block.kind.block? && block.block_parameters.empty?
      @has_scope = true
      locals = @frame.locals.dup
      scope = TaskScope.new(@frame.slots, tail, [] of Int32, OwnerJoin.new(@frame))
      @frame.scopes << scope
      first = @cases.size
      @storage.body.scope(first)
      emit("ad_scope_enter(r, t);")
      edges = @frame.loan_edges
      @frame.loan_edges = edges.copy_with(on_cancel: edges.after)
      scope.owners.arm { statements(children(block).flat_map { |part| sequence(part) }, tail, block) }
      @frame.loan_edges = edges
      @frame.heap.try(&.events.push(HeapDrain.new(first)))
      @frame.scopes.pop
      @frame.locals = locals
      @frame.slots = scope.base
      emit("ad_scope_leave(r, t);") unless tail
      scope.exits.each { |pc| @cases[pc] = "t->pc = #{@cases.size}; ad_scope_abort(r, t, 1);" }
      finish("0") if tail && !scope.exits.empty?
      scope.owners.merge
    end

    private def statements(nodes : Array(SyntaxNode), tail : Bool, owner : SyntaxNode) : Bool
      previous_depth, reachable = @frame.owner_statement_depth, @frame.owner_reachable?
      @frame.loan_root = nodes if previous_depth < 0
      if previous_depth < 0 && !no_alloc?
        index_owner_writes(nodes)
        # Worker parameters already exist before the first statement.
        @frame.owners.map! do |region|
          name = region.name.not_nil!
          region.copy_with(home: field_home(name, @frame.locals[name].kind, region, @frame.root_writes.has_key?(name)))
        end
      end
      @frame.owner_statement_depth = @frame.depth
      outer_loans, edges = @frame.named_loans, @frame.loan_edges
      @frame.named_loans = outer_loans.dup
      last = nil.as(Hash(String, Int32)?)
      if tail && nodes.empty?
        reject(owner, "scheduled functions must produce #{@frame.result_type}") if @frame.typed_result?
        finish("0")
      end
      continues = true
      window = nil.as(HeapWindow?)
      nodes.each_with_index do |node, i|
        unless @frame.named_loans.empty?
          last ||= loan_ends(nodes, edges)
          enter_loan_statement(last, i, edges)
        end
        first = @cases.size
        heap = @frame.heap
        name = advice_owner_name if heap && !@frame.borrowed?
        from = heap.try(&.events.size) || 0
        # Still lower and validate unreachable source, but a later
        # statement cannot restore a path that has already exited.
        @frame.owner_reachable = reachable && continues
        continues = false unless statement(node, tail && i == nodes.size - 1, window, owner.span.end_byte)
        window = name ? heap_window(window, node, name, first, from) : nil
        # Nested statements claim their own steps first. A loop owns its
        # test and back edge, while its body keeps the inner locations.
        if offsets = @profile_offsets
          (first...@cases.size).each { |pc| offsets[pc] ||= node.span.start_byte }
        end
      end
      leaving = @frame.owners.select { |region| owning_block?(region) }
      unless leaving.empty?
        window.try(&.finish(@heap_analysis.not_nil!))
        # Terminal paths release through task cleanup.
        emit_drops(leaving) unless tail
        forget_owners(leaving)
      end
      @frame.named_loans, @frame.loan_edges = outer_loans, edges
      @frame.owner_statement_depth, @frame.owner_reachable = previous_depth, reachable
      continues
    end

    # PC order differs from source order. Walk the sealed revision once.
    # Line zero is reserved for synthetic dispatches such as entry jumps.
    def profile_map : NamedTuple(lines: Array(Int32), sha256: String)?
      return unless offsets = @profile_offsets
      lines = Array.new(@cases.size, 0)
      cursor = 0_i64
      line = 1
      offsets.to_a.sort_by(&.[1]).each do |pc, offset|
        while cursor < offset
          byte = @tree.revision.byte_at(cursor)
          cursor += 1
          if byte == 10 || (byte == 13 && (cursor == @tree.revision.byte_size || @tree.revision.byte_at(cursor) != 10))
            line += 1
          end
        end
        lines[pc] = line
      end
      {lines: lines, sha256: Digest::SHA256.hexdigest(@tree.revision.bytes)}
    end

    private def scoped(node : SyntaxNode, tail : Bool = false) : Bool
      locals = @frame.locals.dup
      slots = @frame.slots
      @frame.depth += 1
      continues = statements(sequence(node), tail, node)
      @frame.depth -= 1
      @frame.locals = locals
      @frame.slots = slots
      continues
    end

    # A listener, like a while loop, owns only its innermost break/next
    # targets and unwinds only scopes entered inside that loop.
    private def local_loop(start : Int32, node : SyntaxNode? = nil, &) : Tuple(Int32, Bool)
      previous_owners = @frame.loop_owners
      reachable = @frame.owner_reachable?
      owners = OwnerJoin.new(@frame)
      # An unknown test or a drained source can exit before the first
      # iteration. A literal test either skips the body or never exits.
      if node && (test = children(node).first).kind.bool_literal?
        enters = (test.value == "true") == node.kind.while?
        @frame.owner_reachable = reachable && enters
        owners.edge(@frame.owners) unless enters
      else
        owners.edge(@frame.owners)
      end
      @frame.loop_owners = owners
      previous_scopes = @frame.loop_scopes
      @frame.loop_scopes = @frame.scopes.size
      previous_head, previous_breaks = @frame.loop_head, @frame.breaks
      @frame.loop_head, @frame.breaks = start, [] of Int32
      # Every handler may run again, including a different listen arm.
      # Loans declared inside the body are fresh on each iteration.
      edges = @frame.loan_edges
      head = @frame.named_loans.keys
      @frame.loan_edges = edges.copy_with(after: head, on_next: head, on_break: edges.after)
      yield
      @frame.loan_edges = edges
      done = @cases.size
      @storage.body.loop_from(start)
      @frame.heap.try(&.events.push(HeapLoop.new(start, node.try { |loop_node| heap_loop_edit(loop_node) })))
      @frame.breaks.each { |pc| jump(pc, done) }
      @frame.loop_head, @frame.breaks = previous_head, previous_breaks
      @frame.loop_scopes = previous_scopes
      @frame.loop_owners = previous_owners
      @frame.owner_reachable = reachable
      {done, owners.merge}
    end

    private def loop_handler(block : SyntaxNode, offset : Int32, fields : Array(Kind), start : Int32, label : String, backing : Int32? = nil) : Nil
      params = block.block_parameters
      unless params.size == fields.size
        reject(block, "fragment loop requires a byte slice and #{fields.size - 1} completion flag(s)") if label == "fragment"
        reject(block, "each_csv_row requires one row parameter") if fields.first? == Kind::CsvRow
        reject(block, label == "on" ? "on block parameter count must match the event payload" : "each requires one byte slice parameter")
      end
      locals = @frame.locals.dup
      slots = @frame.slots
      names = Set(String).new
      # The payload slot lives until the next iteration. Read-only bindings
      # may alias its fields, including a multiword payload across an await.
      params.each_with_index do |param, i|
        reject(block, "#{label} requires flat block parameters") if param.tuple?
        field = fields[i]
        unless param.discard?
          reject(block, "duplicate #{label} block parameter") unless names.add?(param.name)
          @frame.locals[param.name] = Local.new(offset, field, field.in?(Kind::ByteSlice, Kind::CsvRow) ? @frame : nil, backing: backing)
        end
        offset += field.width
      end
      @frame.depth += 1
      @pattern_bindings << names
      loop_body(block) { statements(children(block).flat_map { |part| sequence(part) }, false, block) }
      @pattern_bindings.pop
      @frame.depth -= 1
      @frame.locals = locals
      @frame.slots = slots
      jump(reserve, start)
    end

    # Returns whether control can reach the next statement in this list.
    private def statement(node : SyntaxNode, tail : Bool, window : HeapWindow?, block_end : Int64) : Bool
      parts = children(node)
      # Scratch values survive suspension through their consuming step.
      # Only bindings that remain in scope need slots in the next statement.
      base = @frame.slots
      if node.kind.call? && node.call_form == CallForm::PropertyWrite
        refill_field(node, parts.last, tail)
        @frame.slots = base
        return true
      end
      if owned_operation?(node, "release")
        reject(node, "release requires a following result") if tail
        leaving = consume_owned(parts.first, release: true)
        # Only a resolved owner operation can supply the later release.
        window.try(&.finish(@heap_analysis.not_nil!, @facts.not_nil!.location(node), @cases.size))
        emit_drops(leaving)
        forget_owners(leaving)
        return true
      end
      candidate = node.kind.assign? ? parts.last : node
      if candidate.kind.try_propagation? && children(candidate).first.kind.call_with_block?
        header, block = children(children(candidate).first)
        if record = awaited_record_call(header)
          target = parts.first if node.kind.assign?
          iterate_records(header, record, block, tail, target)
          return true
        end
      end
      if node.kind.call_with_block?
        call, block = parts
        if cursor = csv_cursor(call)
          iterate_csv_fields(call, block, cursor, tail)
          return true
        end
        if self.class.byte_iteration?(@tree, call)
          iterate_bytes(call, block, tail)
          return true
        end
        if task_scope_call?(call)
          return task_scope(block, tail)
        end
        if listen_call?(call)
          listen(call, block, tail)
          return true
        end
      elsif scope_cancel?(node)
        scope = @frame.scopes.last?
        reject(node, "scope.cancel requires an enclosing task scope") unless scope
        reject(node, "scope.cancel cannot produce an Int32 result") if scope.tail && @frame.typed_result?
        # An exit through the containing scope skips the loop's normal
        # epilogue. An inner scope exit keeps the current record live.
        emit("t->read_count = 0;") if @frame.record_loop.try(&.[:scopes]) == @frame.scopes.size
        leaving, retained = @frame.owners.partition { |region| region.scopes == @frame.scopes.size }
        scope.owners.edge(retained) if @frame.owner_reachable?
        emit_drops(leaving)
        scope.exits << reserve
        return false
      end
      case node.kind
      when .case?
        reject(node, "scheduled case requires match") unless node.value == "match"
        return match_statement(node, tail)
      when .if?, .unless?
        test = condition(parts[0])
        @frame.slots = base
        branch = reserve
        yes = @cases.size
        join = OwnerJoin.new(@frame)
        join.arm { branch_scope(parts[0], parts[1], node.kind.if?, tail) }
        skip = reserve
        no = @cases.size
        join.arm { branch_scope(parts[0], parts[2], node.kind.unless?, tail) }
        jump(skip, @cases.size)
        yes, no = no, yes if node.kind.unless?
        local_branch(branch, test, yes, no)
        return join.merge
      when .while?, .until?
        @has_loop = true
        reject(node, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
        start = @cases.size
        @frame.depth += 1
        test = condition(parts[0])
        @frame.depth -= 1
        @frame.slots = base
        branch = reserve
        done, continues = local_loop(start, node) do
          loop_body(node) { scoped(parts[1]) }
          jump(reserve, start)
        end
        yes, no = branch + 1, done
        yes, no = no, yes if node.kind.until?
        bound = prefix_bound(parts[0]) if node.kind.while? && start == branch
        local_branch(branch, test, yes, no, bound: bound)
        finish("0") if tail
        return continues
      when .break?, .next?
        head = @frame.loop_head
        reject(node, "loop control requires a local loop without a value") unless head && parts.empty?
        leaving, retained = @frame.owners.partition { |region| region.loop_head == head }
        emit_drops(leaving)
        count = @frame.scopes.size - @frame.loop_scopes
        emit("ad_scope_abort(r, t, #{count});") if count > 0
        if node.kind.break?
          @frame.loop_owners.not_nil!.edge(retained) if @frame.owner_reachable?
          @frame.breaks << reserve
        else
          check_owner_backedge(node, retained)
          jump(reserve, head)
        end
        return false
      when .failure_return?
        kind = @frame.failure
        reject(node, "a scheduled failure requires an enclosing fails clause") unless kind
        fail_worker(typed_value(parts.first, kind))
        @frame.slots = base
        return false
      when .return?
        reject(node, "a scheduled return requires one #{@frame.result_type}") unless parts.size == 1
        result = typed_value(parts[0], @frame.result_type)
        unwind = @frame.scopes.empty? ? "" : "ad_scope_abort(r, t, #{@frame.scopes.size}); "
        complete_worker(result, unwind)
        @frame.slots = base
        return false
      when .assign?, .op_assign?
        target, rhs = parts
        reject(target, "a scheduled assignment requires a local") unless target.kind.var?
        reject_pattern_write(target)
        name = target.name.not_nil!
        previous = @frame.locals[name]?
        if node.kind.assign? && previous && previous.kind.owns_buffer? && previous.kind != Kind::OwnedBytes
          reject(target, "an owned buffer cannot be captured by another task") unless previous.owner.same?(@frame)
          reject(target, "cannot initialize an owning struct through a loan") if previous.loan
          reject(node, "an owning struct initialization requires a following result") if tail
          refill_place_value(node, OwnerPlace.new(name, previous.slot, 0, previous.kind), rhs)
          @frame.slots = base
          return true
        end
        if node.kind.assign? && owned_operation?(rhs, "move")
          reject(target, "a buffer move requires a fresh local") if previous
          reject(node, "a buffer cannot escape as a result") if tail
          from = children(rhs).first
          place = owner_place(from).not_nil!
          regions = consume_owned(from)
          # A later write to this projection or an enclosing field must
          # not mutate the extracted aggregate's scalar metadata.
          slot = place.base
          if place.kind != Kind::OwnedBytes && @frame.owners.any? { |r| place.covers?(r) && r.vacant }
            slot = allocate(target, place.kind)
            emit(assign_value(slot, frame_value(place.base, place.kind)))
          end
          @frame.locals[name] = Local.new(slot, place.kind, @frame)
          bind_owned(target, place.kind, regions.map(&.slot), block_end)
          return true
        end
        if node.kind.assign? && owned_operation?(rhs, "borrow")
          reject(target, "a borrow requires a fresh local") if previous
          reject(node, "a borrow cannot escape as a result") if tail
          place = owner_place(children(rhs).first).not_nil!
          reject(rhs, "use slice to borrow bytes") if place.kind == Kind::OwnedBytes
          @frame.named_loans[name] = require_complete(rhs, place).map(&.slot)
          @frame.locals[name] = Local.new(place.base, place.kind, @frame, loan: place)
          return true
        end
        if node.kind.assign? && slice_operand?(rhs)
          reject(target, "a byte slice requires a fresh local") if previous
          reject(node, "a byte slice cannot escape as a result") if tail
          value = byte_slice(rhs)
          @frame.slots = base
          slot = allocate(target, Kind::ByteSlice)
          @frame.locals[name] = Local.new(slot, Kind::ByteSlice, @frame, backing: value.backing)
          @frame.named_loans[name] = value.backing.try { |id| [id] } || [] of Int32
          emit(assign_value(slot, value))
          return true
        end
        if node.kind.assign? && (capacity = read_buffer_capacity(rhs))
          reject(target, "a read buffer requires a fresh local") if previous
          reject(target, "a task may declare one read buffer") if @frame.read_buffer || @frame.uses_owned_buffer?
          reject(node, "a read buffer cannot be a task result") if tail
          @frame.read_buffer = name
          @frame.locals[name] = Local.new(allocate(target, Kind::ReadBuffer), Kind::ReadBuffer)
          @has_read_buffer = true
          @storage.body.pool(@cases.size, (capacity + 3) // 4)
          emit("ad_buffer_init(r, t, #{capacity});")
          return true
        end
        if node.kind.op_assign?
          current = local(target)
          if node.name == "+" && rhs.kind.number_literal? && rhs.integer_literal.try(&.int32_value) == 1 && (index = prefix_slot(target))
            advance = PrefixAdvance.new(index)
          end
          value = arithmetic(node, current, expression(rhs), advance)
        else
          value = expression(rhs, bind_owner: true)
          if value.kind == Kind::OwnedBytes
            reject(target, "a buffer requires a fresh local") if previous
            reject(node, "a buffer cannot escape as a result") if tail
            @frame.slots = base
            @frame.locals[name] = Local.new(base, Kind::OwnedBytes, @frame)
            bind_owned(target, value.kind, value.owner_slots.not_nil!, block_end)
            return true
          end
          if value.kind.owns_buffer?
            reject(target, "an owning struct requires a fresh local") if previous
            reject(node, "an owning struct cannot escape as a result") if tail
            @frame.slots = base
            slot = allocate(target, value.kind)
            @frame.locals[name] = Local.new(slot, value.kind, @frame)
            bind_owned(target, value.kind, value.owner_slots.not_nil!, block_end)
            emit(assign_value(slot, value))
            return true
          end
          value = coerce(rhs, value, previous.kind) if previous && !previous.kind.alternatives.empty?
        end
        if value.kind.unit? || value.kind.descriptor? || (previous && value.kind != previous.kind)
          reject(node, "a scheduled assignment requires a stable, copyable local type")
        end
        @frame.slots = base
        if previous && (scope = @frame.scopes.last?) && previous.slot < scope.base && value.kind.handles?
          reject(node, "cannot assign a handle-bearing value outside its task scope")
        end
        slot = previous.try(&.slot) || allocate(target, value.kind)
        immutable = !previous && @heap_analysis.try(&.writes[{@worker_ref, name}]) == 1
        bound = heap_capacity(rhs) if immutable && value.kind.int?
        @frame.locals[name] = Local.new(slot, value.kind, capacity: bound, launch: immutable ? value.launch : nil)
        # A multiword result may already occupy its final frame range.
        # Keep the private turn and its full write mask. Only an exact
        # word-for-word identity can skip the overlapping-copy snapshot.
        destination = frame_value(slot, value.kind)
        emit_local(slot, width: value.kind.width, checked: false, prefix: advance) do |private_step|
          private_step && value.kind.width > 1 && value.words == destination.words ? "" : assign_value(slot, value)
        end
        value = destination
      when .nop?
        value = Value.new("0", Kind::Unit)
      else
        value = expression(node)
        reject(node, "a fallible task handle cannot be discarded") if value.kind.failure
        emit("(void)(#{value.code});") unless tail || value.kind.unit?
        @frame.slots = base
      end
      if tail
        if @frame.typed_result?
          reject(node, "scheduled functions must produce Int32") if @frame.result_type.int? && !value.kind.int?
          finish(coerce(node, value, @frame.result_type))
        else
          reject(node, "scheduled task results must be Int32") unless value.kind.int? || value.kind.unit?
          finish(value.code)
        end
      end
      true
    end
  end
end
