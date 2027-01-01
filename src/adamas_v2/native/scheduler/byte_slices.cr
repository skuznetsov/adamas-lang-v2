module AdamasV2
  private class SchedulerProgram
    # A declared value type with the same spelling keeps its identity.
    private def builtin_byte_type?(name : String) : Bool
      !@type_scopes[@tree]?.try(&.has_key?(name)) &&
        !@aliases.has_key?(name) && !@declarations.has_key?(name)
    end

    # A slice is an owner-relative pair, never a general message type.
    # The parser already distinguishes generic parameter types from calls.
    private def byte_slice_type?(node : SyntaxNode) : Bool
      return true if path?(node, "Bytes") && builtin_byte_type?("Bytes")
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
      readable_buffer?(source) || slice_operand?(source)
    end

    # An unnamed view can be live while lowering sibling arguments, a
    # subslice bound or an index. A read in one of those operands would
    # replace the prefix before the earlier operand is consumed.
    private def borrowing_bytes(backing : Int32? = nil, &)
      previous = @frame.pinned_pool?
      added = backing && @frame.pinned_slots.add?(backing)
      @frame.pinned_pool = true unless backing
      result = yield
      @frame.pinned_slots.delete(backing) if backing && added
      @frame.pinned_pool = previous
      result
    end

    private def byte_slice(node : SyntaxNode) : Value
      return byte_slice(children(node).first) if node.kind.expressions_paren? && node.child_count == 1
      reject(node, "expected a borrowed Slice(UInt8)") unless slice_operand?(node)
      if node.kind.var?
        binding = @frame.locals[node.name.not_nil!]
        reject(node, "a byte slice cannot be captured by another task") unless binding.owner.same?(@frame)
        return frame_value(binding.slot, Kind::ByteSlice).copy_with(backing: binding.backing)
      end
      parts = children(node)
      source = parts.shift
      reject(node, "slice expects an optional offset and length") if parts.size > 2
      # Keep provenance in the compiler. Slice words still carry just
      # offset and length, including across nested helper calls.
      if readable_buffer?(source)
        parent = ["0", "t->read_count"]
        backing = buffer_slot(source)
      else
        view = byte_slice(source)
        parent, backing = view.words, view.backing
      end
      borrowing_bytes(backing) do
        offset = parts.empty? ? "0" : integer(parts.first)
        count = parts.size == 2 ? integer(parts.last) : "0"
        output(node, Kind::ByteSlice) do |dst|
          "#{select_owner(backing)}ad_slice_make(r, t, #{parent[0]}, #{parent[1]}, #{offset}, #{count}, #{parts.size < 2 ? 1 : 0}, #{dst});"
        end.copy_with(backing: backing)
      end
    end

    protected def self.each_call?(call : SyntaxNode) : Bool
      call.kind.call? && call.name == "each" && call.child_count > 0 &&
        call.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
    end

    # Recognize only the two immediate consumers. No iterator value can
    # escape or be confused with a user function named split, lines or each.
    protected def self.byte_iteration?(tree : SyntaxTree, call : SyntaxNode) : Bool
      return false unless each_call?(call)
      source = tree.resolve(call.children.first)
      source.kind.call? && source.name.in?("split", "lines") && source.child_count > 0 &&
        source.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
    end

    private def iterate_bytes(call : SyntaxNode, block : SyntaxNode, tail : Bool) : Nil
      reject(call, "byte iteration expects each with a block and no arguments") unless call.child_count == 1 && block.kind.block?
      reject(call, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
      source = children(call).first
      args = children(source)
      receiver = args.shift
      lines = source.name == "lines"
      reject(source, "lines takes no arguments") if lines && !args.empty?
      reject(source, "split requires one UInt8 separator") unless lines || args.size == 1
      base = @frame.slots
      view = byte_slice(receiver)
      @frame.slots = base
      cursor = allocate(source, Kind::ByteSlice)
      emit(assign_value(cursor, view))
      borrowing_bytes(view.backing) do
        # Snapshot before entering the loop, even for a mutable local.
        separator = "-1"
        unless lines
          slot = allocate(source)
          value = typed_value(args.first, @types["UInt8"])
          emit(assign_value(slot, value))
          @frame.slots = slot + 1
          separator = "t->v[#{slot}]"
        end
        field = allocate(block, Kind::ByteSlice)
        @has_loop = true
        start = reserve
        done, _ = local_loop(start) do
          loop_handler(block, field, [Kind::ByteSlice], start, "each", view.backing)
        end
        @cases[start] = "#{select_owner(view.backing)}t->pc = ad_slice_next(r, t, #{cursor}, #{field}, #{separator}) ? #{start + 1} : #{done};"
      end
      @frame.slots = base
      finish("0") if tail
    end

    private def slice_index(node : SyntaxNode, receiver : SyntaxNode, arg : SyntaxNode) : Value
      view = byte_slice(receiver)
      borrowing_bytes(view.backing) do
        index = integer(arg)
        # Deliberately outside PrefixRead. Its loop proof is relative to
        # the whole buffer and would discard the inner slice's bounds.
        output(node) { |dst| "#{select_owner(view.backing)}ad_slice_get(r, t, #{view.code}, #{view.words[1]}, #{index}, #{dst});" }
      end
    end
  end
end
