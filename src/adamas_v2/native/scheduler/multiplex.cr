module AdamasV2
  private class SchedulerProgram
    private record ListenSource, kind : String, slot : Int32, layout : String, fields : Array(Kind), body : SyntaxNode

    # Snapshot handles and intervals once, in declaration order. A named
    # completion cursor instead advances in its original frame on delivery.
    private def listen_source(event : SyntaxNode, body : SyntaxNode) : ListenSource
      unless event.kind.call? && event.call_form == CallForm::ParenthesizedDirect && event.child_count == 1
        reject(event, "listen do requires a source with one parenthesized argument")
      end
      arg = children(event).first
      name = event.name.not_nil!
      base = @frame.slots
      case name
      when "after_ms", "every_ms", "idle_ms"
        slot = listen_interval(arg, name)
        2.times { allocate(arg) } # Absolute deadline, low and high words.
        kind = {"after_ms" => "AD_M_AFTER", "every_ms" => "AD_M_EVERY", "idle_ms" => "AD_M_IDLE"}[name]
        ListenSource.new(kind, slot, "0, 0", [] of Kind, body)
      when "readable", "writable"
        value = expression(arg)
        reject(arg, "#{name} requires a descriptor") unless value.kind.descriptor?
        @frame.slots = base
        @has_mux_io = true
        ListenSource.new(name == "readable" ? "AD_M_READ" : "AD_M_WRITE", value.descriptor_slot.not_nil!, "0, 0", [] of Kind, body)
      when "receive", "completed"
        value = expression(arg)
        @frame.slots = base
        if name == "receive"
          element = value.kind.element || reject(arg, "receive requires a channel")
          kind, layout, fields = "AD_M_CHANNEL", transport(element), [element]
        else
          reject(event, "completed requires an enclosing task scope") if @frame.scopes.empty?
          @has_completions = true
          if row = value.kind.completion_row
            reject(arg, "completed requires a named completion cursor") unless arg.kind.var?
            layout = "#{value.kind.width - 1}, #{row.outcome.try(&.width) || 0}"
            return ListenSource.new("AD_M_CURSOR", @frame.locals[arg.name].slot, layout, [Kind::Int, row], body)
          end
          reject(arg, "completed requires a task or completion cursor") unless value.kind.task?
          kind = "AD_M_TASK"
          layout = "0, #{value.kind.failure.try(&.width) || 0}"
          fields = [settlement_type(value.kind)]
        end
        slot = allocate(arg)
        emit("t->v[#{slot}] = #{value.code};")
        ListenSource.new(kind, slot, layout, fields, body)
      else
        reject(event, "unknown listen source '#{name}'")
      end
    end

    private def multiplex(call : SyntaxNode, block : SyntaxNode, tail : Bool) : Nil
      reject(block, "listen takes no block parameters") unless block.block_parameters.empty?
      @has_mux = true
      base = @frame.slots
      turn = allocate(call)
      emit("t->v[#{turn}] = -1;")
      sources = [] of ListenSource
      listener_arms(block) do |event, body, arm|
        reject(arm, "listen requires 1..8 sources") if sources.size == 8
        sources << listen_source(event, body)
      end
      reject(block, "listen requires 1..8 sources") if sources.empty?
      idle = sources.count { |s| s.kind == "AD_M_IDLE" }
      reject(block, "duplicate idle_ms handler") if idle > 1
      reject(block, "idle_ms requires another listen source") if idle == sources.size

      # Later operands may have moved a descriptor. Validate access only
      # after all of them have been evaluated, before the first wait.
      setup = String::Builder.new
      sources.each_with_index do |source, i|
        if source.kind.in?("AD_M_READ", "AD_M_WRITE")
          descriptor_access(source.body, source.slot, source.kind == "AD_M_WRITE")
        end
        success = source.kind.in?("AD_M_TASK", "AD_M_CURSOR") ? source.fields.last.variants["ok"].first.width : 0
        setup << "ad_mux_arm(t, #{i}, #{source.kind}, #{source.slot}, #{source.layout}, #{success}); "
      end
      dst = @frame.slots
      sources.max_of { |s| s.fields.sum(&.width) }.times { allocate(call) }
      start = @cases.size
      emit("#{setup.to_s}ad_mux_wait(r, t, #{sources.size}, #{turn}, #{dst});")
      dispatch = reserve
      actions = String::Builder.new
      done, _ = local_loop(start) do
        sources.each_with_index do |source, i|
          actions << "if (t->selected == #{i}) { "
          actions << "t->v[#{turn}] = #{(i + 1) % sources.size}; " unless source.kind == "AD_M_IDLE"
          actions << "t->selected = -1; " unless source.kind == "AD_M_CHANNEL"
          actions << "t->pc = #{@cases.size}; return; } "
          listen_handler(source.body, dst, source.fields, start)
        end
      end
      @cases[dispatch] = "if (t->selected < 0) { t->pc = #{done}; return; } #{actions.to_s}ad_fail(r, AD_INVALID, 0);"
      @frame.slots = base
      finish("0") if tail
    end
  end
end
