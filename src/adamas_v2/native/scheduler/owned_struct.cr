module AdamasV2
  private class SchedulerProgram
    # base is the metadata word in the current frame. offset is relative
    # to the owning root, so two getters of one field share one capability.
    private record OwnerPlace, root : String, base : Int32, offset : Int32, kind : Kind, depth : Int32 = 0 do
      def covers?(region : OwnedRegion) : Bool
        region.name == root && region.offset >= offset && region.offset < offset + kind.width
      end
    end

    private def live_regions(place : OwnerPlace) : Array(OwnedRegion)
      @frame.owners.select do |r|
        !r.vacant && place.covers?(r)
      end
    end

    private def reject_conditional_owner(node : SyntaxNode) : NoReturn
      reject(node, "this buffer may have been moved or released on another branch")
    end

    private def definite_regions(node : SyntaxNode, place : OwnerPlace) : Array(OwnedRegion)
      regions = live_regions(place)
      reject_conditional_owner(node) if regions.any?(&.conditional)
      regions
    end

    private def require_complete(node : SyntaxNode, place : OwnerPlace) : Array(OwnedRegion)
      regions = definite_regions(node, place)
      if regions.size != place.kind.owner_offsets.size
        reject(node, "a partially moved or released struct cannot be moved or borrowed as a whole")
      end
      regions.sort_by(&.offset)
    end

    # A direct projection is an inferred read. Walking through a partial
    # parent is legal as long as the selected subtree is still live.
    private def owner_place(node : SyntaxNode) : OwnerPlace?
      if node.kind.var?
        binding = @frame.locals[node.name]?
        return unless binding && binding.kind.owns_buffer?
        reject(node, "an owned buffer cannot be captured by another task") unless binding.owner.same?(@frame)
        place = binding.loan || OwnerPlace.new(node.name.not_nil!, binding.slot, 0, binding.kind)
      else
        return unless node.kind.call? && node.child_count == 1 &&
                      node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
        parent = owner_place(children(node).first)
        return unless parent && parent.kind.owns_buffer? && (index = parent.kind.readers[node.name]?)
        check_visible_types(node, @reader_types[{parent.kind, node.name.not_nil!}]?)
        delta = parent.kind.fields.first(index).sum(&.width)
        place = OwnerPlace.new(parent.root, parent.base + delta, parent.offset + delta, parent.kind.fields[index], parent.depth + 1)
      end
      if place.kind.owns_buffer?
        regions = live_regions(place)
        reject(node, "a moved or released buffer cannot be used again") if regions.empty?
        reject_conditional_owner(node) if regions.all?(&.conditional)
      end
      place
    end

    # Projected buffers allow reads only. Writable destinations still
    # require a directly owned buffer, obtained by moving the field out.
    private def readable_buffer?(node : SyntaxNode) : Bool
      read_buffer?(node) || owner_place(node).try(&.kind) == Kind::OwnedBytes
    end

    private def buffer_slot(node : SyntaxNode) : Int32?
      place = owner_place(node)
      live_regions(place).first.slot if place && place.kind == Kind::OwnedBytes
    end

    private def owner_type_name(kind : Kind) : String
      kind.name.gsub(Kind::OwnedBytes.name, "ByteBuffer")
    end

    private def move_words(arg : SyntaxNode, kind : Kind, slots : Array(Int32), *, transfer = false) : Array(String)
      unless owned_operation?(arg, "move")
        reject(arg, "#{owner_type_name(kind)} requires an explicit move")
      end
      source = children(arg).first
      place = owner_place(source).not_nil!
      unless place.kind == kind
        reject(arg, "a move requires the exact owning specialization #{owner_type_name(kind)}")
      end
      consume_owned(source, transfer: transfer).each { |region| slots << region.slot }
      kind == Kind::OwnedBytes ? ["0"] : frame_value(place.base, kind).words
    end

    private def construct_owner(node : SyntaxNode, kind : Kind, args : Array(SyntaxNode)) : Value
      reject(node, "wrong number of scheduled value fields") unless args.size == kind.fields.size
      slots = [] of Int32
      words = args.map_with_index do |arg, i|
        field = kind.fields[i]
        next typed_value(arg, field).words unless field.owns_buffer?
        while arg.kind.expressions_paren? && arg.child_count == 1
          arg = children(arg).first
        end
        if field == Kind::OwnedBytes && arg.kind.try_propagation?
          fresh = expression(arg, bind_owner: true)
          reject(arg, "an owning field requires a fresh ByteBuffer") unless fresh.kind == field
          slots.concat(fresh.owner_slots.not_nil!)
          ["0"]
        else
          move_words(arg, field, slots)
        end
      end.flatten
      Value.new(words, kind, owner_slots: slots)
    end
  end
end
