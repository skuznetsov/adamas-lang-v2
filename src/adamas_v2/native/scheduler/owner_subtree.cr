module AdamasV2
  private class SchedulerProgram
    # Check the entire destination before lowering a fallible argument.
    # A missing entry denotes a consumed binding, never an empty field.
    private def refill_subtree(node : SyntaxNode, place : OwnerPlace, rhs : SyntaxNode) : Nil
      fields = @frame.owners.select { |r| place.covers?(r) }
      vacancy = fields.any?(&.vacant)
      if fields.any?(&.conditional)
        reject_conditional_owner(node) unless place.depth == 0
        vacancy ||= fields.any?(&.conditional_gap)
        unless vacancy
          reject(node, "root initialization requires a moved or released field on every continuing path")
        end
      end
      unless fields.size == place.kind.owner_offsets.size && fields.all?(&.home) && vacancy
        subject = place.depth == 0 ? "root" : "subtree"
        reject(node, "#{subject} initialization requires a definitely moved or released field")
      end
      fields.each do |field|
        check_vacancy(node, place, field)
        if @frame.borrowed_slot?(field.slot)
          reject(node, "cannot replace a subtree while a byte slice is borrowed or a struct loan is live")
        end
      end

      # Stage in distinct slots. Each successful operand is registered
      # immediately and covered by ordinary failure and cancellation cleanup.
      if owned_operation?(rhs, "move")
        slots = [] of Int32
        words = move_words(rhs, place.kind, slots, transfer: true)
        value = Value.new(words, place.kind, owner_slots: slots)
      elsif rhs.kind.call? && rhs.name == "new" && rhs.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
        value = expression(rhs, bind_owner: true)
        unless value.kind == place.kind && value.owner_slots
          reject(rhs, "initialization requires the exact owning specialization #{owner_type_name(place.kind)}")
        end
      else
        reject(rhs, "subtree initialization requires a constructor or an explicit move")
      end

      # The RHS may have taken another leaf of the target. Only the
      # survivors are dropped. Commit in one scheduler step so no task
      # observes a partially installed aggregate, even on cancellation.
      targets = @frame.owners.select { |r| place.covers?(r) }.sort_by(&.offset)
      code = String.build do |io|
        io << drop_code(targets)
        targets.each_with_index do |target, i|
          io << relocate_owner(value.owner_slots.not_nil![i], target.slot)
          publish_field(target)
        end
        io << assign_value(place.base, value)
      end
      emit(code)
    end
  end
end
