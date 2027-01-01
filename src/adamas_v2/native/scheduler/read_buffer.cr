module AdamasV2
  private class SchedulerProgram
    # Scheduling hint only. Descriptor I/O excludes await elision.
    # Recheck the successor against the final private edges at emission.
    @read_resumes = [] of Int32

    # A read buffer is a noncopyable task binding. Ordinary StaticArray
    # values keep their normal by-value layout and constant indexing rules.
    private def read_buffer_capacity(node : SyntaxNode) : Int32?
      return unless node.kind.call? && node.name == "uninitialized" && node.child_count == 1 &&
                    node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      type = children(node).first
      return unless type.kind.generic_application? && type.child_count == 3
      base, element, size = children(type)
      return unless path?(base, "StaticArray") && path?(element, "UInt8")
      capacity = size.integer_literal.try(&.int32_value)
      limit = RunStorage::MAX_BUFFER_BYTES
      reject(size, "a read buffer requires a literal capacity of 1..#{limit} bytes") unless capacity && capacity.in?(1..limit)
      capacity
    end

    def self.buffer_transfer_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.name.in?("read_into", "read_exactly_into", "write_all", "read", "read_exactly") &&
        node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
    end

    private def read_buffer?(node : SyntaxNode) : Bool
      return true if owned_buffer?(node)
      return false unless node.kind.var? && @frame.locals[node.name]?.try(&.kind) == Kind::ReadBuffer
      reject(node, "a task-local read buffer cannot be captured") unless @frame.read_buffer == node.name
      reject(node, "use the yielded record instead of the reserved read buffer") if @frame.record_loop
      true
    end

    private def write_all(site : SyntaxNode, node : SyntaxNode, allow_outcome : Bool) : Value
      reject(node, "write_all requires match or try") unless allow_outcome
      args = children(node)
      reject(node, "await write_all requires one borrowed byte slice") unless args.size == 2 && slice_operand?(args[1])
      error = Kind::WriteError
      reject(node, "write_all requires the built-in WriteError") unless @types[type_key(node, error.name)]? == error
      receiver = args.first
      object = expression(receiver)
      reject(receiver, "await write_all requires a descriptor") unless object.kind.descriptor?
      # A slice bound can itself move the descriptor or suspend. Recheck
      # ownership after lowering it. Only the offset and length survive.
      view = byte_slice(args[1])
      descriptor_access(receiver, object.descriptor_slot.not_nil!, true)
      @has_write = @has_write_all = true
      explain_await(site, node, Kind::Task, "io", error) if @facts
      output(node, outcome_type(error)) do |dst|
        "#{select_owner(view.backing)}ad_write_all(r, t, #{object.code}, #{view.code}, #{view.words[1]}, #{dst});"
      end
    end

    private def check_buffer_write(node : SyntaxNode, destination : SyntaxNode) : Nil
      return unless @frame.borrowed?
      slot = buffer_slot(destination)
      unless slot && !@frame.borrowed_slots.empty? && !@frame.borrowed_slots.includes?(slot)
        reject(node, "cannot replace the buffer while a byte slice is borrowed or a struct loan is live")
      end
    end

    private def read_into(site : SyntaxNode, node : SyntaxNode, allow_outcome : Bool) : Value
      args = children(node)
      # Report a conflicting loan even when the destination is a projection.
      check_buffer_write(node, args[1]) if args.size >= 2
      exact = node.name == "read_exactly_into"
      if exact
        reject(node, "read_exactly_into requires match or try") unless allow_outcome
        reject(node, "await read_exactly_into requires a task-local byte buffer and Int32 count") unless args.size == 3 && read_buffer?(args[1])
        unless @types[type_key(node, Kind::ExactReadError.name)]? == Kind::ExactReadError
          reject(node, "read_exactly_into requires the built-in ExactReadError")
        end
      else
        reject(node, "await read_into requires a task-local byte buffer and optional Int32 limit") unless args.size.in?(2..3) && read_buffer?(args[1])
      end
      receiver = args.first
      object = expression(receiver)
      reject(receiver, "await #{node.name} requires a descriptor") unless object.kind.descriptor?
      limit = args.size == 3 ? integer(args[2]) : "t->read_capacity"
      selection = select_owner(buffer_slot(args[1])) # Recheck after a potentially consuming bound.
      # The bound can suspend or transfer the receiver descriptor. Record the
      # read only after both operands have been lowered.
      descriptor_access(receiver, object.descriptor_slot.not_nil!, false)
      @frame.record_position = nil
      @has_read = true
      if exact
        @has_exact_read = true
        error = Kind::ExactReadError
        explain_await(site, node, Kind::Task, "io", error) if @facts
        return output(node, outcome_type(error)) { |dst| "#{selection}ad_read_into(r, t, #{object.code}, #{dst}, #{limit}, AD_READ_EXACT);" }
      end
      explain_await(site, node, Kind::Task, "io") if @facts
      value = output(node) { |dst| "#{selection}ad_read_into(r, t, #{object.code}, #{dst}, #{limit}, AD_READ_PREFIX);" }
      @read_resumes << @cases.size
      value
    end
  end
end
