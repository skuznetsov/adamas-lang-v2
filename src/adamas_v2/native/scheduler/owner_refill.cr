module AdamasV2
  private class SchedulerProgram
    private class Frame
      # Index statements once per task. Only leaves with a write need
      # to keep an empty slot across an extraction.
      getter field_writes = {} of String => Array(Array(String))
      getter root_writes = {} of String => Array(Int64)
    end

    # One identity per eligible stored leaf, shared by the snapshots of
    # that binding. The compile-time slot never changes across a repeat.
    private class OwnerHome
      getter capacities = [] of HeapCapacity

      # Shallowest written projection that contains this leaf.
      getter depth : Int32
      getter projections = [] of Tuple(Int32, Int32)

      # Follow the physical layout once at binding time. Aliased readers
      # share a projection. A one-field wrapper and its child can start at
      # the same offset, but only the wrapper can repair its own move.
      def initialize(@depth : Int32, kind : Kind, offset : Int32)
        index_projections(kind, offset, 0, 0)
      end

      private def index_projections(kind : Kind, offset : Int32, base : Int32, depth : Int32) : Nil
        return if kind == Kind::OwnedBytes
        @projections << {base, depth} if depth >= @depth
        kind.fields.each do |field|
          if offset < base + field.width
            index_projections(field, offset, base, depth + 1)
            break
          end
          base += field.width
        end
      end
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

    private def index_owner_writes(nodes : Array(SyntaxNode)) : Nil
      pending = nodes.dup
      while node = pending.pop?
        # A child indexes its own statements in its own frame.
        if node.kind.call_with_block? && @tree.resolve(node.children.first).name.in?("spawn", "then")
          next
        end
        if node.kind.assign? && (target = @tree.resolve(node.children.first)).kind.var?
          (@frame.root_writes[target.name.not_nil!] ||= [] of Int64) << target.span.start_byte
        elsif node.kind.call? && node.call_form == CallForm::PropertyWrite && (path = field_path(node))
          (@frame.field_writes[path[0].name.not_nil!] ||= [] of Array(String)) << path[1]
        end
        node.children.each { |ref| pending << @tree.resolve(ref) }
      end
    end

    # Resolve the stored offset even when this is the last missing
    # field. Reading the parent would incorrectly require a live leaf.
    private def refill_place(root : String, base : Int32, kind : Kind, path : Array(String), site : SyntaxNode? = nil) : OwnerPlace?
      offset = 0
      path.each do |name|
        return unless index = kind.readers[name]?
        check_visible_types(site, @reader_types[{kind, name}]?) if site
        offset += kind.fields.first(index).sum(&.width)
        kind = kind.fields[index]
      end
      OwnerPlace.new(root, base + offset, offset, kind, path.size) if kind.owns_buffer?
    end

    # Only a later assignment in the declaring block can restore this
    # local. A sibling arm can independently declare the same name.
    private def root_written?(target : SyntaxNode, block_end : Int64) : Bool
      return false unless writes = @frame.root_writes[target.name]?
      writes.any? { |offset| target.span.end_byte <= offset && offset < block_end }
    end

    private def field_home(name : String, kind : Kind, region : OwnedRegion, root : Bool) : OwnerHome?
      return if kind == Kind::OwnedBytes
      if root
        depth = 0
      else
        return unless paths = @frame.field_writes[name]?
        depth = paths.compact_map do |path|
          place = refill_place(name, 0, kind, path)
          path.size if place && place.covers?(region)
        end.min?
        return unless depth
      end
      home = OwnerHome.new(depth, kind, region.offset)
      if heap = @frame.heap
        home.capacities << heap.owners[region.slot]
        heap.owners[region.slot] = HeapCapacity.new(home: home)
      end
      home
    end

    private def refillable?(place : OwnerPlace, region : OwnedRegion) : Bool
      # All projections covering one leaf are on the same path. An
      # ancestor can be restored only if a write covers it as a whole.
      !!region.home.try { |home| home.depth <= place.depth }
    end

    # A local extraction needs fresh slots while a handoff vacates the
    # originals. In either case cancellation must see the whole move.
    private def extract_fields(node : SyntaxNode, regions : Array(OwnedRegion), transfer : Bool, depth : Int32) : Array(OwnedRegion)
      actions = [] of String
      moved = regions.map do |region|
        index = @frame.owners.index(region).not_nil!
        @frame.owners[index] = region.copy_with(vacant_at: depth)
        if transfer
          actions << "ad_owned_touch(t, #{region.slot});" if @frame.owners.size > 1
          next region
        end
        slot = available_owner(node)
        add_owner(slot, nil, 0)
        actions << relocate_owner(region.slot, slot)
        @frame.owners.last
      end
      emit(actions.join(" ")) unless actions.empty?
      moved
    end

    private def refill_field(node : SyntaxNode, rhs : SyntaxNode, tail : Bool) : Nil
      reject(node, "a field initialization requires a following result") if tail
      path = field_path(node)
      reject(node, "expected a stored ByteBuffer field of a local owner") unless path
      root, fields = path
      name = root.name.not_nil!
      binding = @frame.locals[name]?
      unless binding && binding.kind.owns_buffer? && binding.owner.same?(@frame) && !binding.loan &&
             (place = refill_place(name, binding.slot, binding.kind, fields, node))
        reject(node, "expected a stored ByteBuffer field or owning subtree of a local owner")
      end
      refill_place_value(node, place, rhs)
    end

    private def refill_place_value(node : SyntaxNode, place : OwnerPlace, rhs : SyntaxNode) : Nil
      while rhs.kind.expressions_paren? && rhs.child_count == 1
        rhs = children(rhs).first
      end
      if place.kind != Kind::OwnedBytes
        refill_subtree(node, place, rhs)
        return
      end
      hole = @frame.owners.find { |r| place.covers?(r) }
      unless hole && hole.vacant && hole.home
        reject(node, "field initialization requires a definitely moved or released ByteBuffer field")
      end
      check_vacancy(node, place, hole)
      slot = hole.slot
      if rhs.kind.try_propagation?
        # Only the immediate producer may reuse a vacant leaf directly.
        value = expression(rhs, bind_owner: true, refill: slot)
        reject(rhs, "field initialization requires a fresh ByteBuffer") unless value.kind == Kind::OwnedBytes
      elsif owned_operation?(rhs, "move")
        source = children(rhs).first
        reject(rhs, "field initialization requires a ByteBuffer move") unless owner_place(source).not_nil!.kind == Kind::OwnedBytes
        from = consume_owned(source, transfer: true).first.slot
        emit(relocate_owner(from, slot))
      else
        reject(rhs, "field initialization requires try or an explicit ByteBuffer move")
      end
      publish_field(hole)
    end

    private def check_vacancy(node : SyntaxNode, place : OwnerPlace, region : OwnedRegion) : Nil
      if (depth = region.vacant_at) && depth < place.depth
        reject(node, "initialize the whole moved subtree before accessing its fields")
      end
    end

    private def relocate_owner(from : Int32, slot : Int32) : String
      @frame.owners.reject! { |r| r.slot == from && !r.vacant }
      if heap = @frame.heap
        heap.owners[slot] = heap.owners.delete(from).not_nil!
      end
      "ad_owned_rehome(r, t, #{from}, #{slot});"
    end

    private def publish_field(hole : OwnedRegion) : Nil
      if heap = @frame.heap
        home = hole.home.not_nil!
        home.capacities << heap.owners[hole.slot]
        heap.owners[hole.slot] = HeapCapacity.new(home: home)
      end
      index = @frame.owners.index(hole).not_nil!
      @frame.owners[index] = hole.copy_with(vacant_at: nil, conditional: false, conditional_gap: 0_u64)
    end
  end
end
