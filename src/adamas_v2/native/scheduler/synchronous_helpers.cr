module AdamasV2
  private class SchedulerProgram
    private record SyncHelper, tree : SyntaxTree, node : SyntaxNode, params : Array(Tuple(String, Kind)), result : Kind, failure : Kind?, output : Kind
    private record HelperReturn, slot : Int32, exits : Array(Int32)

    private alias HelperScope = Hash(String, SyncHelper)
    @sync_helpers = [] of SyncHelper
    @helper_scopes = {} of SyntaxTree => HelperScope
    @helper_stack = {} of NodeRef => String
    @helper_checked = Set(NodeRef).new
    @helper_expansions = 0

    private def helper_label : String
      @module_values ? "module helper" : "byte slice helper"
    end

    private def register_sync_helper(node : SyntaxNode, name : String, params : Array(Tuple(String, Kind)), task : Kind) : Nil
      if @tree.adamas_async_worker?(name) || (task.failure && !@module_values) || name.in?("await", "scope", "listen")
        reject(node, "expected an ordinary synchronous helper")
      end
      if params.any? { |_, kind| kind.descriptor? || kind.handles? }
        reject(node, "a #{helper_label} cannot accept handles or descriptors")
      end
      failure = task.failure
      output = failure ? outcome_type(failure, task.result_type) : task.result_type
      helper = SyncHelper.new(@tree, node, params, task.result_type, failure, output)
      @sync_helpers << helper
      helper_scope[name] = helper
    end

    private def helper_scope : HelperScope
      @helper_scopes[@tree] ||= HelperScope.new
    end

    private def helper_context(message : String) : String
      return message if @helper_stack.empty?
      "#{@helper_stack.values.join(" -> ")}: #{message}"
    end

    private def reject_hidden_sync_helper(node : SyntaxNode) : Nil
      if @sync_helpers.any? { |helper| helper.node.name == node.name }
        reject(node, "#{helper_label} '#{node.name}' is not visible here. A direct import and export are required")
      end
    end

    # Argument expressions belong to the caller. Only the signature and
    # body of the callee use its syntax arena, lexical scope and source spans.
    private def in_source_tree(tree : SyntaxTree, &)
      caller = @tree
      begin
        @tree = tree
        yield
      ensure
        @tree = caller
      end
    end

    private def register_module_helpers(origins : ProjectSourceOrigins) : Nil
      root = @tree
      units = origins.origins
      units.each do |origin|
        next if origin.tree.same?(root)
        in_source_tree(origin.tree) do
          if entry = @tree.root_c_exports.first?
            reject(entry, "only the root module can declare a C entry")
          end
          sequence(@tree.resolve(@tree.root)).each do |node|
            next if node.kind.require? || self.class.type_declaration?(node)
            unless (node.kind.function_def? || (@module_values && node.kind.method_def?)) && (name = node.name)
              reject(node, "a scheduled dependency admits only imports, value declarations and synchronous #{helper_label}s")
            end
            if helper_scope.has_key?(name) || name.in?("spawn", "yield_now", "sleep_ms")
              reject(node, "duplicate or reserved scheduled function '#{name}'")
            end
            params, task = signature(node, false)
            unless @module_values || params.any? { |_, kind| kind == Kind::ByteSlice }
              reject(node, "a scheduled dependency requires a Slice(UInt8) helper")
            end
            register_sync_helper(node, name, params, task)
          end
        end
      end

      # Iterate declarations, never imported bindings. A diamond can share
      # one body without making the leaf visible in the root.
      @sync_helpers.each do |helper|
        next unless helper.tree.module_export?(helper.node)
        target = origins.origin_for(helper.tree.revision.unit).not_nil!
        definition = target.ref(helper.node.ref)
        name = helper.node.name.not_nil!
        units.each do |caller|
          next if caller.same?(target) || !origins.admits_call?(caller, definition, target)
          scope = @helper_scopes[caller.tree] ||= HelperScope.new
          if scope.has_key?(name) || (caller.tree.same?(root) && (@workers.has_key?(name) || @name == name))
            reject(helper.node, "ambiguous module function '#{name}' in the same file scope")
          end
          scope[name] = helper
        end
      end
    end

    # Allow local computation and calls to other checked helpers. No
    # scheduler operation, new input buffer or task transfer is admitted.
    private def check_helper_body(node : SyntaxNode) : Nil
      # Pattern constructors bind names. Only a guard executes.
      if node.kind.when_header?
        check_helper_body(children(node).last) if node.value == "guard"
        return
      end
      forbidden = node.kind.call_with_block?
      if node.kind.call?
        case node.call_form
        when CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect
          forbidden = !helper_scope.has_key?(node.name)
          reject_hidden_sync_helper(node) if forbidden
        when CallForm::Receiver, CallForm::ReceiverParenthesized
          receiver = children(node).first
          forbidden = node.name == "uninitialized" || path?(receiver, "Task") || path?(receiver, "Channel")
          if node.name == "new" && (receiver.kind.path? || receiver.kind.generic_application?)
            forbidden ||= resolve_type(receiver).handles?
          end
        end
      end
      reject(node, "a #{helper_label} cannot perform scheduler operations") if forbidden
      children(node).each { |child| check_helper_body(child) }
    end

    private def call_sync_helper(call : SyntaxNode, helper : SyncHelper, args : Array(SyntaxNode), allow_outcome : Bool) : Value
      reject(call, "a fallible module call requires match or try") if helper.failure && !allow_outcome
      unless call.call_form == CallForm::ParenthesizedDirect && args.size == helper.params.size
        reject(call, "a #{helper_label} requires parentheses and matching arguments")
      end
      check_signature_visibility(call, helper)
      dst = allocate(call, helper.output)
      base = @frame.slots
      previous = @frame.borrowed?
      actuals = args.map_with_index do |arg, index|
        kind = helper.params[index][1]
        if kind == Kind::ByteSlice
          view = byte_slice(arg)
          @frame.borrowed = true
          view
        else
          typed_value(arg, kind)
        end
      end
      @frame.borrowed = previous
      lower_sync_helper(call, helper, dst, actuals)
      @frame.slots = base
      frame_value(dst, helper.output)
    end

    # Reuse the scheduler's checked expressions and step boundaries. A
    # helper has its own lexical frame above all live arguments, but uses
    # the same task, pool reservation and cancellation path as the caller.
    private def lower_sync_helper(call : SyntaxNode, helper : SyncHelper, dst : Int32, actuals : Array(Value)?) : Nil
      ref = helper.node.ref
      reject(call, "recursive #{helper_label}") if @helper_stack.has_key?(ref)
      @helper_stack[ref] = helper.node.name.not_nil!
      @helper_expansions += 1
      reject(call, "too many #{helper_label} expansions") if @helper_expansions > 256
      parent, bindings = @frame, @pattern_bindings
      @pattern_bindings = [] of Set(String)
      @frame = Frame.new(slots: parent.slots)
      @frame.typed_result = true
      @frame.result_type = helper.result
      @frame.failure = helper.failure
      @frame.borrowed = true
      target = HelperReturn.new(dst, [] of Int32)
      @frame.helper_return = target
      helper.params.each_with_index do |(param, kind), i|
        slot = allocate(call, kind)
        @frame.locals[param] = Local.new(slot, kind, kind == Kind::ByteSlice ? @frame : nil)
        emit(assign_value(slot, actuals[i])) if actuals
      end
      in_source_tree(helper.tree) do
        body = function_body(helper.node)
        body.each { |statement| check_helper_body(statement) } if @helper_checked.add?(ref)
        statements(body, true, helper.node)
      end
      target.exits.each { |pc| @cases[pc] = "t->pc = #{@cases.size}; #{@cases[pc]}" }
      @frame, @pattern_bindings = parent, bindings
      @helper_stack.delete(ref)
    end

    # A synchronous failure exits only this helper. Its caller owns the
    # outcome and decides whether to match it or propagate it to its task.
    private def complete_helper(target : HelperReturn, value : Value, failed : Bool) : Nil
      if error = @frame.failure
        kind = outcome_type(error, @frame.result_type)
        padding = Array.new(kind.width - 1 - value.kind.width, "0")
        value = Value.new([failed ? "1" : "0"] + value.words + padding, kind)
      end
      target.exits << @cases.size
      @cases << assign_value(target.slot, value)
    end

    # Never publish dead helper code. Still type-check it and its call
    # graph, independently of whether any reachable reader uses it.
    private def check_unused_sync_helpers : Nil
      return if @helper_checked.size == @sync_helpers.size
      parent = @frame
      cases, edges, offsets, looped = @cases, @local_edges, @profile_offsets, @has_loop
      @cases = [] of String
      @local_edges = {} of Int32 => LocalEdge
      @profile_offsets = nil
      @sync_helpers.each do |helper|
        next if @helper_checked.includes?(helper.node.ref)
        @frame = Frame.new
        dst = allocate(helper.node, helper.output)
        lower_sync_helper(helper.node, helper, dst, nil)
      end
      @frame = parent
      @cases, @local_edges, @profile_offsets, @has_loop = cases, edges, offsets, looped
    end
  end
end
