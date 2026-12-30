module AdamasV2
  private class SchedulerProgram
    private record SliceHelper, tree : SyntaxTree, node : SyntaxNode, params : Array(Tuple(String, Kind)), result : Kind
    private record SliceReturn, slot : Int32, exits : Array(Int32)

    private alias SliceScope = Hash(String, SliceHelper)
    @slice_helpers = [] of SliceHelper
    @slice_scopes = {} of SyntaxTree => SliceScope
    @slice_stack = {} of NodeRef => String
    @slice_checked = Set(NodeRef).new
    @slice_expansions = 0

    # A slice is an owner-relative pair, never a general message type.
    # The parser already distinguishes generic parameter types from calls.
    private def byte_slice_type?(node : SyntaxNode) : Bool
      return false unless (node.kind.generic_type? || node.kind.generic_application?) && node.child_count == 2
      base, element = children(node)
      path?(base, "Slice") && path?(element, "UInt8")
    end

    private def slice_operand?(node : SyntaxNode) : Bool
      return slice_operand?(children(node).first) if node.kind.expressions_paren? && node.child_count == 1
      if node.kind.var?
        return @frame.locals[node.name]?.try(&.kind) == Kind::ByteSlice
      end
      return false unless node.kind.call? && node.name == "slice" && node.child_count > 0 &&
                          node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      source = children(node).first
      read_buffer?(source) || slice_operand?(source)
    end

    # An unnamed view can be live while lowering sibling arguments, a
    # subslice bound or an index. A read in one of those operands would
    # replace the prefix before the earlier operand is consumed.
    private def borrowing_bytes(&)
      previous = @frame.borrowed?
      @frame.borrowed = true
      result = yield
      @frame.borrowed = previous
      result
    end

    private def byte_slice(node : SyntaxNode) : Value
      return byte_slice(children(node).first) if node.kind.expressions_paren? && node.child_count == 1
      reject(node, "expected a borrowed Slice(UInt8)") unless slice_operand?(node)
      if node.kind.var?
        binding = @frame.locals[node.name.not_nil!]
        reject(node, "a byte slice cannot be captured by another task") unless binding.owner.same?(@frame)
        return frame_value(binding.slot, Kind::ByteSlice)
      end
      parts = children(node)
      source = parts.shift
      reject(node, "slice expects an optional offset and length") if parts.size > 2
      parent = read_buffer?(source) ? ["0", "t->read_count"] : byte_slice(source).words
      borrowing_bytes do
        offset = parts.empty? ? "0" : integer(parts.first)
        count = parts.size == 2 ? integer(parts.last) : "0"
        output(node, Kind::ByteSlice) do |dst|
          "ad_slice_make(r, t, #{parent[0]}, #{parent[1]}, #{offset}, #{count}, #{parts.size < 2 ? 1 : 0}, #{dst});"
        end
      end
    end

    private def slice_index(node : SyntaxNode, receiver : SyntaxNode, arg : SyntaxNode) : Value
      view = byte_slice(receiver)
      borrowing_bytes do
        index = integer(arg)
        # Deliberately outside PrefixRead. Its loop proof is relative to
        # the whole buffer and would discard the inner slice's bounds.
        output(node) { |dst| "ad_slice_get(r, t, #{view.code}, #{view.words[1]}, #{index}, #{dst});" }
      end
    end

    private def register_slice_helper(node : SyntaxNode, name : String, params : Array(Tuple(String, Kind)), task : Kind) : Nil
      if @tree.adamas_async_worker?(name) || task.failure || name.in?("await", "scope", "listen")
        reject(node, "a byte slice requires an ordinary synchronous helper")
      end
      if params.any? { |_, kind| kind.descriptor? || kind.handles? }
        reject(node, "a byte slice helper cannot accept handles or descriptors")
      end
      helper = SliceHelper.new(@tree, node, params, task.result_type)
      @slice_helpers << helper
      slice_scope[name] = helper
    end

    private def slice_scope : SliceScope
      @slice_scopes[@tree] ||= SliceScope.new
    end

    private def slice_context(message : String) : String
      return message if @slice_stack.empty?
      "#{@slice_stack.values.join(" -> ")}: #{message}"
    end

    private def reject_hidden_slice_helper(node : SyntaxNode) : Nil
      if @slice_helpers.any? { |helper| helper.node.name == node.name }
        reject(node, "byte slice helper '#{node.name}' is not visible here. A direct import and export are required")
      end
    end

    # Argument expressions belong to the caller. Only the signature and
    # body of the callee use its syntax arena, lexical scope and source spans.
    private def in_slice_tree(tree : SyntaxTree, &)
      caller = @tree
      begin
        @tree = tree
        yield
      ensure
        @tree = caller
      end
    end

    private def register_slice_modules(origins : ProjectSourceOrigins) : Nil
      root = @tree
      units = origins.origins
      units.each do |origin|
        next if origin.tree.same?(root)
        in_slice_tree(origin.tree) do
          # The root's nominal types and aliases are private. In particular
          # an interned layout cannot make its name visible in another file.
          @tree.nodes.each do |node|
            next unless node.kind.path? && (head = node.children.first?)
            name = @tree.resolve(head).name
            if @declarations.has_key?(name) || @aliases.has_key?(name)
              reject(node, "a root type is not visible in a byte slice module")
            end
          end
          if entry = @tree.root_c_exports.first?
            reject(entry, "only the root module can declare a C entry")
          end
          sequence(@tree.resolve(@tree.root)).each do |node|
            next if node.kind.require?
            unless node.kind.function_def? && (name = node.name)
              reject(node, "a scheduled dependency admits only imports and synchronous byte slice helpers")
            end
            if slice_scope.has_key?(name) || name.in?("spawn", "yield_now", "sleep_ms")
              reject(node, "duplicate or reserved scheduled function '#{name}'")
            end
            params, task = signature(node, false)
            unless params.any? { |_, kind| kind == Kind::ByteSlice }
              reject(node, "a scheduled dependency requires a Slice(UInt8) helper")
            end
            register_slice_helper(node, name, params, task)
          end
        end
      end

      # Iterate declarations, never imported bindings. A diamond can share
      # one body without making the leaf visible in the root.
      @slice_helpers.each do |helper|
        next unless helper.tree.module_export?(helper.node)
        target = origins.origin_for(helper.tree.revision.unit).not_nil!
        definition = target.ref(helper.node.ref)
        name = helper.node.name.not_nil!
        units.each do |caller|
          next if caller.same?(target) || !origins.admits_call?(caller, definition, target)
          scope = @slice_scopes[caller.tree] ||= SliceScope.new
          if scope.has_key?(name) || (caller.tree.same?(root) && (@workers.has_key?(name) || @name == name))
            reject(helper.node, "ambiguous module function '#{name}' in the same file scope")
          end
          scope[name] = helper
        end
      end
    end

    # Allow local computation and calls to other checked helpers. No
    # scheduler operation, new input buffer or task transfer is admitted.
    private def check_slice_body(node : SyntaxNode) : Nil
      forbidden = node.kind.call_with_block?
      if node.kind.call?
        case node.call_form
        when CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect
          forbidden = !slice_scope.has_key?(node.name)
          reject_hidden_slice_helper(node) if forbidden
        when CallForm::Receiver, CallForm::ReceiverParenthesized
          receiver = children(node).first
          forbidden = node.name == "uninitialized" || path?(receiver, "Task") || path?(receiver, "Channel")
          if node.name == "new" && (receiver.kind.path? || receiver.kind.generic_application?)
            forbidden ||= resolve_type(receiver).handles?
          end
        end
      end
      reject(node, "a byte slice helper cannot perform scheduler operations") if forbidden
      children(node).each { |child| check_slice_body(child) }
    end

    private def call_slice_helper(call : SyntaxNode, helper : SliceHelper, args : Array(SyntaxNode)) : Value
      unless call.call_form == CallForm::ParenthesizedDirect && args.size == helper.params.size
        reject(call, "a byte slice helper requires parentheses and matching arguments")
      end
      dst = allocate(call, helper.result)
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
      lower_slice_helper(call, helper, dst, actuals)
      @frame.slots = base
      frame_value(dst, helper.result)
    end

    # Reuse the scheduler's checked expressions and step boundaries. A
    # helper has its own lexical frame above all live arguments, but uses
    # the same task, pool reservation and cancellation path as the caller.
    private def lower_slice_helper(call : SyntaxNode, helper : SliceHelper, dst : Int32, actuals : Array(Value)?) : Nil
      ref = helper.node.ref
      reject(call, "recursive byte slice helper") if @slice_stack.has_key?(ref)
      @slice_stack[ref] = helper.node.name.not_nil!
      @slice_expansions += 1
      reject(call, "too many byte slice helper expansions") if @slice_expansions > 256
      parent, bindings = @frame, @pattern_bindings
      @pattern_bindings = [] of Set(String)
      @frame = Frame.new(slots: parent.slots)
      @frame.typed_result = true
      @frame.result_type = helper.result
      @frame.borrowed = true
      target = SliceReturn.new(dst, [] of Int32)
      @frame.slice_return = target
      helper.params.each_with_index do |(param, kind), i|
        slot = allocate(call, kind)
        @frame.locals[param] = Local.new(slot, kind, kind == Kind::ByteSlice ? @frame : nil)
        emit(assign_value(slot, actuals[i])) if actuals
      end
      in_slice_tree(helper.tree) do
        body = function_body(helper.node)
        body.each { |statement| check_slice_body(statement) } if @slice_checked.add?(ref)
        statements(body, true, helper.node)
      end
      target.exits.each { |pc| @cases[pc] = "t->pc = #{@cases.size}; #{@cases[pc]}" }
      @frame, @pattern_bindings = parent, bindings
      @slice_stack.delete(ref)
    end

    # Never publish dead helper code. Still type-check it and its call
    # graph, independently of whether any reachable reader uses it.
    private def check_unused_slice_helpers : Nil
      return if @slice_checked.size == @slice_helpers.size
      parent = @frame
      cases, edges, offsets, looped = @cases, @local_edges, @profile_offsets, @has_loop
      @cases = [] of String
      @local_edges = {} of Int32 => LocalEdge
      @profile_offsets = nil
      @slice_helpers.each do |helper|
        next if @slice_checked.includes?(helper.node.ref)
        @frame = Frame.new
        dst = allocate(helper.node, helper.result)
        lower_slice_helper(helper.node, helper, dst, nil)
      end
      @frame = parent
      @cases, @local_edges, @profile_offsets, @has_loop = cases, edges, offsets, looped
    end
  end
end
