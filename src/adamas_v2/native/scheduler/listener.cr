module AdamasV2
  private class SchedulerProgram
    private def listener_call?(call : SyntaxNode, name : String) : Bool
      call.kind.call? && call.name == name &&
        call.call_form.in?(CallForm::Implicit, CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
    end

    # Only the header has contextual names. A local called message changes
    # the parser's leaf from Call to Var without changing the selector.
    private def message_selector?(event : SyntaxNode) : Bool
      event.name == "message" && event.child_count == 0 &&
        (event.kind.var? || (event.kind.call? && event.call_form == CallForm::Implicit))
    end

    private def listener_block(block : SyntaxNode) : Nil
      # The sealed tree has already validated the delimiter pair (end or }).
      ending = block.end_span
      unless block.kind.block? && ending && ending.end_byte - ending.start_byte == "end".bytesize
        reject(block, "listen and on require do ... end blocks")
      end
    end

    private def listener_arms(block : SyntaxNode, &) : Nil
      children(block).flat_map { |child| sequence(child) }.each do |arm|
        reject(arm, "listen accepts only on blocks") unless arm.kind.call_with_block?
        header, body = children(arm)
        unless listener_call?(header, "on") && header.child_count == 1
          reject(header, "listen requires on with exactly one event")
        end
        listener_block(body)
        event = children(header).first
        yield event, body, arm
      end
    end

    private def listen(call : SyntaxNode, block : SyntaxNode, tail : Bool) : Nil
      reject(call, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
      listener_block(block)
      return multiplex(call, block, tail) if call.child_count == 0
      unless call.child_count == 1 && block.block_parameters.empty?
        reject(call, "listen requires one channel and no block parameters")
      end
      base = @frame.slots
      source = expression(children(call).first)
      element = source.kind.element || reject(call, "listen requires a channel")
      @frame.slots = base
      channel = allocate(call, source.kind)
      emit(assign_value(channel, source))

      variants = {} of Int32 => SyntaxNode
      message = idle = duration = nil.as(SyntaxNode?)
      listener_arms(block) do |event, body, arm|
        if listener_call?(event, "idle_ms") && event.call_form == CallForm::ParenthesizedDirect
          reject(event, "duplicate idle_ms handler") if idle
          unless event.child_count == 1 && body.block_parameters.empty?
            reject(arm, "idle_ms requires one interval and no block parameters")
          end
          duration = children(event).first
          idle = body
        elsif message_selector?(event)
          reject(event, "duplicate message handler") if message
          message = body
        else
          owner, key = variant_path(event)
          reject(event, "on variant must belong to the channel element type") unless owner == element
          tag = element.variants.keys.index(key).not_nil!
          reject(event, "duplicate on variant") if variants.has_key?(tag)
          variants[tag] = body
        end
      end
      if message
        reject(block, "on message cannot be combined with variant handlers") unless variants.empty?
      elsif variants.empty? || variants.size != element.variants.size
        reject(block, "listen must handle every channel variant or use on message")
      end

      # Snapshot both operands once. Each new receive arms a fresh relative
      # deadline. Handler suspension never overlaps another receive here.
      interval = duration ? "t->v[#{listen_interval(duration)}]" : "-1"
      slot = allocate(call, element)
      start = @cases.size
      emit("ad_recv(r, t, (const int[]){t->v[#{channel}]}, 1, #{transport(element)}, #{slot}, #{interval}, NULL, AD_RECV_LISTEN);")
      dispatch = reserve
      actions = String::Builder.new
      done = local_loop(start) do
        if idle
          actions << "if (t->selected < 0) { t->pc = #{@cases.size}; return; } "
          listen_handler(idle, slot, [] of Kind, start)
        end
        if message
          actions << "t->pc = #{@cases.size};"
          listen_handler(message, slot, [element], start)
        else
          fields = element.variants.values
          variants.each do |tag, handler|
            actions << "if (t->v[#{slot}] == #{tag}) { t->pc = #{@cases.size}; return; } "
            listen_handler(handler, slot + 1, fields[tag], start)
          end
          actions << "ad_fail(r, AD_INVALID, 0);"
        end
      end
      @cases[dispatch] = "if (t->receive_mode == AD_RECV_DRAINED) { t->pc = #{done}; return; } #{actions.to_s}"
      @frame.slots = base
      finish("0") if tail
    end

    private def listen_interval(node : SyntaxNode, name = "idle_ms") : Int32
      if (literal = node.integer_literal.try(&.int32_value)) && literal <= 0
        reject(node, "#{name} requires a positive interval")
      end
      base = @frame.slots
      ms = timeout(node)
      @frame.slots = base
      slot = allocate(node)
      emit("t->v[#{slot}] = #{ms}; if (t->v[#{slot}] <= 0) ad_fail(r, AD_INVALID, 0);")
      slot
    end

    private def listen_handler(block : SyntaxNode, offset : Int32, fields : Array(Kind), start : Int32) : Nil
      params = block.block_parameters
      reject(block, "on block parameter count must match the event payload") unless params.size == fields.size
      locals = @frame.locals.dup
      slots = @frame.slots
      names = Set(String).new
      # The receive slot lives until the next iteration. Read-only bindings
      # may alias its fields, including a multiword payload across an await.
      params.each_with_index do |param, i|
        reject(block, "on requires flat block parameters") if param.tuple?
        field = fields[i]
        unless param.discard?
          reject(block, "duplicate on block parameter") unless names.add?(param.name)
          @frame.locals[param.name] = Local.new(offset, field)
        end
        offset += field.width
      end
      @frame.depth += 1
      @pattern_bindings << names
      statements(children(block).flat_map { |part| sequence(part) }, false, block)
      @pattern_bindings.pop
      @frame.depth -= 1
      @frame.locals = locals
      @frame.slots = slots
      jump(reserve, start)
    end
  end
end
