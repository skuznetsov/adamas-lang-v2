module AdamasV2
  private class SchedulerProgram
    private def local(node : SyntaxNode) : Value
      binding = @frame.locals[node.name]?
      reject(node, "unknown or uninitialized scheduled local '#{node.name}'") unless binding
      slot = binding.slot if binding.kind.descriptor?
      if slot && @frame.moved.includes?(slot)
        reject(node, "a moved descriptor cannot be used again")
      end
      Value.new("t->v[#{binding.slot}]", binding.kind, slot)
    end

    private def typed_value(node : SyntaxNode, kind : Kind) : Value
      result = expression(node)
      reject(node, "expected #{kind} in scheduled expression") unless result.kind == kind
      result
    end

    private def integer(node : SyntaxNode) : String
      typed_value(node, Kind::Int).code
    end

    private def condition(node : SyntaxNode) : String
      typed_value(node, Kind::Bool).code
    end

    private def output(node : SyntaxNode, kind : Kind = Kind::Int, & : Int32 -> String) : Value
      dst = allocate(node)
      emit(yield dst)
      Value.new("t->v[#{dst}]", kind)
    end

    private def effect(action : String) : Value
      emit(action)
      Value.new("0", Kind::Unit)
    end

    private def expression(node : SyntaxNode) : Value
      args = children(node)
      case node.kind
      when .var?
        return local(node)
      when .number_literal?
        n = node.integer_literal.try(&.int32_value)
        reject(node, "scheduled literals must fit Int32") unless n
        return Value.new(n == Int32::MIN ? "INT32_MIN" : n.to_s, Kind::Int)
      when .bool_literal?
        return Value.new(node.value == "true" ? "1" : "0", Kind::Bool)
      when .expressions_paren?
        return expression(args.first) if args.size == 1
      when .not?
        return Value.new("(!#{condition(args.first)})", Kind::Bool)
      when .and?, .or?
        lhs = condition(args.first)
        dst = allocate(node)
        branch = reserve
        @frame.depth += 1
        rhs = condition(args.last)
        @frame.depth -= 1
        emit("t->v[#{dst}] = #{rhs};")
        test = node.kind.and? ? "t->v[#{dst}]" : "!t->v[#{dst}]"
        @cases[branch] = "t->v[#{dst}] = #{lhs}; t->pc = #{test} ? #{branch + 1} : #{@cases.size};"
        return Value.new("t->v[#{dst}]", Kind::Bool)
      when .call_with_block?
        call, block = args
        if call.name == "spawn" && call.child_count == 0 && call.call_form.in?(CallForm::Implicit, CallForm::ParenthesizedDirect) &&
           block.kind.block? && block.block_parameters.empty?
          return spawn_block(block)
        end
      when .call?
        case node.call_form
        when CallForm::Operator
          if args.size == 2
            left = expression(args[0])
            right = expression(args[1])
            return arithmetic(node, left, right)
          end
        when CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect
          return spawn_worker(args.first) if node.name == "spawn" && args.size == 1
          return effect("ad_sleep(r, t, #{integer(args.first)});") if node.name == "sleep_ms" && args.size == 1
          return effect("") if node.name == "yield_now" && args.empty?
        when CallForm::Receiver, CallForm::ReceiverParenthesized
          return receiver_call(node, args.shift, args)
        end
      end
      reject(node, "unsupported scheduled expression '#{node.name || node.kind}'")
    end

    private def arithmetic(node : SyntaxNode, a : Value, b : Value) : Value
      op = node.name
      if op.in?("==", "!=") && a.kind.bool? && b.kind.bool?
        return Value.new("(#{a.code} #{op} #{b.code})", Kind::Bool)
      end
      unless a.kind.int? && b.kind.int?
        reject(node, "scheduled arithmetic requires Int32 operands")
      end
      case op
      when "==", "!=", "<", "<=", ">", ">="
        Value.new("(#{a.code} #{op} #{b.code})", Kind::Bool)
      when "+", "-", "*"
        builtin = {"+" => "add", "-" => "sub", "*" => "mul"}[op]
        output(node) do |dst|
          "if (__builtin_#{builtin}_overflow(#{a.code}, #{b.code}, &t->v[#{dst}])) ad_fail(r, AD_OVERFLOW, 0);"
        end
      else
        reject(node, "unsupported scheduled operator '#{op}'")
      end
    end

    private def receiver_call(node : SyntaxNode, receiver : SyntaxNode, args : Array(SyntaxNode)) : Value
      if receiver.kind.generic_application? && node.name == "new"
        reject(node, "expected Channel(Int32).new with optional capacity") unless channel_type?(receiver) && args.size <= 1
        capacity = args.empty? ? "0" : integer(args.first)
        return output(node, Kind::Channel) { |dst| "ad_channel_new(r, t, #{capacity}, #{dst});" }
      end
      if path?(receiver, "Channel")
        if node.name == "selected" && args.empty?
          return output(node) { |dst| "t->v[#{dst}] = t->selected;" }
        end
        if node.name.in?("select", "select_for")
          timed = node.name == "select_for"
          reject(node, "Channel.select_for requires milliseconds, fallback and channels") if timed && args.size < 3
          ms = timed ? integer(args.shift) : nil
          fallback = timed ? integer(args.shift) : "0"
          reject(node, "a receive choice requires 1..8 channels") unless args.size.in?(1..8)
          ids = args.map { |arg| typed_value(arg, Kind::Channel).code }
          return receive(node, ids, ms, fallback, false)
        end
        reject(node, "unknown scheduled Channel operation")
      end
      object = expression(receiver)
      id = object.code
      case object.kind
      when .channel?
        case node.name
        when "send"
          return effect("ad_send(r, t, #{id}, #{integer(args.first)}, -1, -1);") if args.size == 1
        when "send_for"
          if args.size == 2
            value = integer(args.first)
            ms = integer(args.last)
            return output(node, Kind::Bool) { |dst| "#{guard_timeout(ms)}ad_send(r, t, #{id}, #{value}, #{ms}, #{dst});" }
          end
        when "receive"
          return receive(node, [id], nil, "0", false) if args.empty?
        when "receive_or"
          return receive(node, [id], nil, integer(args.first), true) if args.size == 1
        when "receive_for"
          return receive(node, [id], integer(args.first), integer(args.last), false) if args.size == 2
        when "close"
          return effect("ad_close(r, #{id});") if args.empty?
        end
      when .task?
        if node.name == "join" && args.empty?
          return output(node) { |dst| "ad_join(r, t, #{id}, #{dst}, -1, 0);" }
        end
        if node.name == "join_for" && args.size == 2
          ms = integer(args.first)
          fallback = integer(args.last)
          return output(node) { |dst| "#{guard_timeout(ms)}ad_join(r, t, #{id}, #{dst}, #{ms}, #{fallback});" }
        end
        return effect("ad_cancel(r, t, #{id});") if node.name == "cancel" && args.empty?
      when .descriptor?
        if node.name == "await_bytes" && args.size == 1
          width = integer(args.first)
          # Computing the width may itself suspend or spawn a worker.
          slot = object.descriptor_slot.not_nil!
          reject(receiver, "a moved descriptor cannot be used again") if @frame.moved.includes?(slot)
          @frame.used << slot
          return output(node) { |dst| "ad_read(r, t, #{id}, #{width}, #{dst});" }
        end
      else
      end
      reject(node, "invalid scheduled receiver or arguments for '#{node.name}'")
    end

    private def guard_timeout(ms : String?) : String
      ms ? "if ((#{ms}) < 0) { ad_fail(r, AD_INVALID, 0); return; } " : ""
    end

    private def receive(node : SyntaxNode, ids : Array(String), ms : String?, fallback : String, or_closed : Bool) : Value
      output(node) do |dst|
        "#{guard_timeout(ms)}ad_recv(r, t, (const int[]){#{ids.join(", ")}}, #{ids.size}, #{dst}, #{ms || -1}, #{fallback}, #{or_closed ? 1 : 0});"
      end
    end

    private def move_mask(node : SyntaxNode, ids : Enumerable(Int32)) : String
      bits = [] of String
      ids.each do |id|
        reject(node, "a moved descriptor cannot be used again") unless @frame.moved.add?(id)
        reject(node, "a descriptor transfer requires an unconditional spawn") unless @frame.depth == 0
        @frame.used << id
        bits << "(UINT64_C(1) << t->v[#{id}])"
      end
      bits.empty? ? "0" : bits.join(" | ")
    end

    private def spawn_block(block : SyntaxNode) : Value
      parent = @frame
      entry = reserve
      @frame = Frame.new(parent.locals.dup, parent.slots)
      @frame.moved = parent.moved.dup
      statements(children(block).flat_map { |part| sequence(part) }, true)
      transfer = @frame.used
      @frame = parent
      mask = move_mask(block, transfer)
      dst = allocate(block)
      @cases[entry] = "t->pc = #{@cases.size}; ad_spawn(r, t, #{entry + 1}, #{dst}, #{mask});"
      Value.new("t->v[#{dst}]", Kind::Task)
    end

    private def spawn_worker(call : SyntaxNode) : Value
      worker = @workers[call.name]?
      unless call.kind.call? && call.call_form == CallForm::ParenthesizedDirect && worker && call.child_count == worker.params.size
        reject(call, "spawn requires a declared worker with matching arguments")
      end
      transfer = [] of Int32
      args = children(call).map_with_index do |arg, index|
        kind = worker.params[index][1]
        value = typed_value(arg, kind)
        transfer << value.descriptor_slot.not_nil! if kind.descriptor?
        value.code
      end
      mask = move_mask(call, transfer)
      output(call, Kind::Task) do |dst|
        setup = args.map_with_index { |arg, index| "r->tasks[t->v[#{dst}]].v[#{index}] = #{arg};" }.join(" ")
        "ad_spawn(r, t, #{worker.entry}, #{dst}, #{mask}); if (!r->error) { #{setup} }"
      end
    end
  end
end
