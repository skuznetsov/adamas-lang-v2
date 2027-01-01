module AdamasV2
  private class SchedulerProgram
    private class Frame
      # Index statements once per task. Only leaves with a write need
      # to keep an empty slot across an extraction.
      getter field_writes = {} of String => Array(Array(String))
    end

    # One identity per eligible stored leaf, shared by the snapshots of
    # that binding. The compile-time slot never changes across a repeat.
    private class OwnerHome
      getter capacities = [] of HeapCapacity
    end

    private def field_path(node : SyntaxNode) : Tuple(SyntaxNode, Array(String))?
      parts = [node.name.not_nil!.rchop('=')]
      receiver = children(node).first
      while receiver.kind.call? && receiver.child_count == 1 &&
            receiver.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
        parts << receiver.name.not_nil!
        receiver = children(receiver).first
      end
      {receiver, parts.reverse!} if receiver.kind.var?
    end

    private def index_field_writes(nodes : Array(SyntaxNode)) : Nil
      pending = nodes.dup
      while node = pending.pop?
        # A child indexes its own statements in its own frame.
        if node.kind.call_with_block? && @tree.resolve(node.children.first).name.in?("spawn", "then")
          next
        end
        if node.kind.call? && node.call_form == CallForm::PropertyWrite && (path = field_path(node))
          (@frame.field_writes[path[0].name.not_nil!] ||= [] of Array(String)) << path[1]
        end
        node.children.each { |ref| pending << @tree.resolve(ref) }
      end
    end

    # Resolve the stored offset even when this is the last missing
    # field. Reading the parent would incorrectly require a live leaf.
    private def refill_offset(kind : Kind, path : Array(String), site : SyntaxNode? = nil) : Int32?
      offset = 0
      path.each do |name|
        return unless index = kind.readers[name]?
        check_visible_types(site, @reader_types[{kind, name}]?) if site
        offset += kind.fields.first(index).sum(&.width)
        kind = kind.fields[index]
      end
      offset if kind == Kind::OwnedBytes
    end

    private def field_home(name : String, kind : Kind, region : OwnedRegion) : OwnerHome?
      return unless paths = @frame.field_writes[name]?
      return unless paths.any? { |path| refill_offset(kind, path) == region.offset }
      home = OwnerHome.new
      if heap = @frame.heap
        home.capacities << heap.owners[region.slot]
        heap.owners[region.slot] = HeapCapacity.new(home: home)
      end
      home
    end

    # Local extraction needs a new descriptor while the old field's
    # slot stays reserved. A worker handoff empties the slot itself.
    private def extract_field(node : SyntaxNode, region : OwnedRegion, transfer : Bool) : OwnedRegion
      index = @frame.owners.index(region).not_nil!
      @frame.owners[index] = region.copy_with(vacant: true)
      if transfer
        emit("ad_owned_touch(t, #{region.slot});") if @frame.owners.size > 1
        return region
      end
      slot = available_owner(node)
      add_owner(slot, nil, 0)
      if heap = @frame.heap
        heap.owners[slot] = heap.owners.delete(region.slot).not_nil!
      end
      emit("ad_owned_rehome(r, t, #{region.slot}, #{slot});")
      @frame.owners.last
    end

    private def refill_field(node : SyntaxNode, rhs : SyntaxNode, tail : Bool) : Nil
      reject(node, "a field initialization requires a following result") if tail
      path = field_path(node)
      reject(node, "expected a stored ByteBuffer field of a local owner") unless path
      root, fields = path
      name = root.name.not_nil!
      binding = @frame.locals[name]?
      unless binding && binding.kind.owns_buffer? && binding.owner.same?(@frame) && !binding.loan &&
             (offset = refill_offset(binding.kind, fields, node))
        reject(node, "expected a stored ByteBuffer field of a local owner")
      end
      hole = @frame.owners.find { |r| r.name == name && r.offset == offset }
      unless hole && hole.vacant && (home = hole.home)
        reject(node, "field initialization requires a definitely moved or released ByteBuffer field")
      end
      slot = hole.slot
      while rhs.kind.expressions_paren? && rhs.child_count == 1
        rhs = children(rhs).first
      end
      if rhs.kind.try_propagation?
        # A fresh allocation can go straight into the reserved slot.
        # Only the success edge below restores the field.
        value = expression(rhs, bind_owner: true, refill: slot)
        reject(rhs, "field initialization requires a fresh ByteBuffer") unless value.kind == Kind::OwnedBytes
      elsif owned_operation?(rhs, "move")
        source = children(rhs).first
        reject(rhs, "field initialization requires a ByteBuffer move") unless owner_place(source).not_nil!.kind == Kind::OwnedBytes
        from = consume_owned(source, transfer: true).first.slot
        emit("ad_owned_rehome(r, t, #{from}, #{slot});")
        @frame.owners.reject! { |r| r.slot == from && !r.vacant }
        if heap = @frame.heap
          heap.owners[slot] = heap.owners.delete(from).not_nil!
        end
      else
        reject(rhs, "field initialization requires try or an explicit ByteBuffer move")
      end
      if heap = @frame.heap
        home.capacities << heap.owners[slot]
        heap.owners[slot] = HeapCapacity.new(home: home)
      end
      index = @frame.owners.index(hole).not_nil!
      @frame.owners[index] = hole.copy_with(vacant: false)
    end
  end
end
