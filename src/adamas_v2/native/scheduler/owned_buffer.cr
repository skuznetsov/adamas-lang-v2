module AdamasV2
  private class SchedulerProgram
    # One backing store per task keeps every slice relative to a single
    # owner. No pointer is ever placed in the copyable frame words.
    private record OwnedRegion, name : String?, depth : Int32, loop_head : Int32?, scopes : Int32

    private def bind_owned(name : String) : Nil
      @frame.owned = OwnedRegion.new(name, @frame.depth, @frame.loop_head, @frame.scopes.size)
    end

    private def owner_binding(node : SyntaxNode) : Local?
      return unless node.kind.var?
      binding = @frame.locals[node.name]?
      return unless binding && binding.kind.owns_buffer?
      reject(node, "an owned buffer cannot be captured by another task") unless binding.owner.same?(@frame)
      live = binding.loan ? @frame.borrowed? && !!@frame.owned : @frame.owned.try(&.name) == node.name
      reject(node, "a moved or released buffer cannot be used again") unless live
      binding
    end

    private def owned_buffer?(node : SyntaxNode) : Bool
      owner_binding(node).try(&.kind) == Kind::OwnedBytes
    end

    private def owned_operation?(node : SyntaxNode, operation : String) : Bool
      node.kind.call? && node.name == operation && node.child_count == 1 &&
        node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) && !!owner_binding(children(node).first)
    end

    # Depth includes short-circuit operands and loop tests. A nested
    # scope can also skip the move by taking a scope.cancel exit.
    private def owning_block? : Bool
      region = @frame.owned
      !!region && region.depth == @frame.depth && region.scopes == @frame.scopes.size
    end

    private def consume_owned(node : SyntaxNode, *, pending = false) : Nil
      reject(node, "cannot move or release a buffer while a byte slice is borrowed or a struct loan is live") if @frame.borrowed?
      unless owning_block?
        reject(node, "a buffer can only move or release in its owning block")
      end
      # The name dies at the move. Keep the lexical cleanup region and
      # exclusive reservation until all remaining operands have completed.
      region = @frame.owned.not_nil!
      @frame.owned = pending ? region.copy_with(name: nil) : nil
    end

    private def prepare_owned(node : SyntaxNode, allow_outcome : Bool) : Nil
      unproven(node, "#{node.name} allocates a ByteBuffer") if no_alloc?
      reject(node, "an owned buffer requires match or try") unless allow_outcome
      if @frame.read_buffer || @frame.owned || @frame.borrowed? || @frame.helper_return
        reject(node, "an owned buffer requires an exclusive task buffer")
      end
      unless @types[type_key(node, Kind::AllocationError.name)]? == Kind::AllocationError
        reject(node, "an owned buffer requires the built-in AllocationError")
      end
      @frame.uses_owned_buffer = true
      @has_read_buffer = @has_owned_buffer = true
    end

    private def owned_new(node : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool) : Value
      prepare_owned(node, allow_outcome)
      reject(node, "ByteBuffer.new requires one Int32 capacity") unless args.size == 1
      capacity = integer(args.first)
      heap_allocation(node, args.first, "ByteBuffer.new")
      output(node, outcome_type(Kind::AllocationError, Kind::OwnedBytes)) do |dst|
        "ad_owned_new(r, t, #{capacity}, #{dst});"
      end
    end

    private def owned_read(site : SyntaxNode, node : SyntaxNode, allow_outcome : Bool) : Value
      prepare_owned(node, allow_outcome)
      args = children(node)
      reject(node, "await #{node.name} requires one Int32 count") unless args.size == 2
      object = expression(args.first)
      reject(args.first, "await #{node.name} requires a descriptor") unless object.kind.descriptor?
      limit = integer(args.last)
      heap_allocation(site, args.last, node.name.not_nil!)
      descriptor_access(args.first, object.descriptor_slot.not_nil!, false)
      exact = node.name == "read_exactly"
      io_error = exact ? Kind::ExactReadError : Kind::ReadError
      unless @types[type_key(node, io_error.name)]? == io_error
        reject(node, "await #{node.name} requires the built-in #{io_error.name}")
      end
      error = union_type(node, [Kind::AllocationError, io_error])
      @has_read = @has_exact_read = true
      explain_await(site, node, Kind::Task, "io", error, Kind::OwnedBytes) if @facts
      output(node, outcome_type(error, Kind::OwnedBytes)) do |dst|
        "ad_owned_read(r, t, #{object.code}, #{dst}, #{limit}, #{exact ? 1 : 0});"
      end
    end
  end
end
