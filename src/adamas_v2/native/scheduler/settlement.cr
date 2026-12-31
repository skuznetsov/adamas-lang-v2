module AdamasV2
  private class SchedulerProgram
    # A settlement is a value snapshot. It carries neither a task handle
    # nor a reference to a frame that might be recycled after scope exit.
    private def settlement_type(task : Kind) : Kind
      error = task.failure
      success = task.result_type
      key = "<settled:#{task}>"
      @types[key] ||= begin
        variants = {"ok" => [success]}
        variants["error"] = [error] if error
        variants["cancelled"] = [] of Kind
        Kind.new(key, 1 + Math.max(success.width, error.try(&.width) || 0), variants: variants, outcome: error, settled: true)
      end
    end

    private def settlement_tasks(node : SyntaxNode, args : Array(SyntaxNode)) : Array(Value)
      reject(node, "Task.#{node.name} requires an enclosing task scope") if @frame.scopes.empty?
      tasks = args.map { |arg| expression(arg) }
      if tasks.size == 1 && tasks.first.kind.indexed?
        list = tasks.first
        tasks = list.kind.fields.map_with_index { |_, index| project_field(node, list, index) }
      end
      task = tasks.first?.try(&.kind)
      unless task && task.task? && tasks.all? { |item| item.kind == task }
        reject(node, "Task.#{node.name} requires a nonempty list of tasks of the same type")
      end
      tasks
    end

    private def all_settled(node : SyntaxNode, args : Array(SyntaxNode)) : Value
      tasks = settlement_tasks(node, args)
      tasks.each { |task| heap_join(task) }
      task = tasks.first.kind
      row = settlement_type(task)
      array = fixed_array(node, row, tasks.size)
      dst = allocate(node, array)
      @has_settlement = true
      ids = tasks.map(&.code).join(", ")
      # An incomplete batch parks on its first live member. Retrying this
      # step reuses the already evaluated handles without spawning again.
      @cases << "if (ad_all_settled(r, t, (const int[]){#{ids}}, #{tasks.size}, #{dst}, #{task.result_type.width}, #{task.failure.try(&.width) || 0})) t->pc = #{@cases.size + 1};"
      frame_value(dst, array)
    end

    # A cursor is a value in the owner's frame. Each position holds its
    # original handle until delivered. Copies advance independently.
    private def as_completed(node : SyntaxNode, args : Array(SyntaxNode)) : Value
      tasks = settlement_tasks(node, args)
      error = tasks.first.kind.failure
      row = settlement_type(tasks.first.kind)
      key = "<as_completed:#{row},#{tasks.size}>"
      kind = @types[key] ||= Kind.new(key, tasks.size + 1, completion_row: row)
      dst = allocate(node, kind)
      @has_completions = true
      ids = tasks.map(&.code).join(", ")
      emit("ad_as_completed(r, t, (const int[]){#{ids}}, #{tasks.size}, #{dst}, #{error.try(&.width) || 0});")
      frame_value(dst, kind)
    end

    private def completion_read(node : SyntaxNode, receiver : SyntaxNode, object : Value, row : Kind, args : Array(SyntaxNode)) : Value
      if node.name == "remaining" && args.empty?
        return output(node) { |dst| "t->v[#{dst}] = #{object.code};" }
      end
      reject(node, "expected next or remaining without arguments") unless node.name == "next" && args.empty?
      reject(node, "next requires an enclosing task scope") if @frame.scopes.empty?
      reject(receiver, "next requires a named completion cursor") unless receiver.kind.var?
      base = @frame.locals[receiver.name].slot
      key = "<completed:#{row}>"
      event = @types[key] ||= begin
        kind = Kind.new(key, row.width + 1, fields: [Kind::Int, row])
        kind.readers["index"] = 0
        kind.readers["result"] = 1
        kind
      end
      dst = allocate(node, event)
      # Retry the same read after a wake. Only delivery advances the cursor.
      @cases << "if (ad_next_completed(r, t, #{base}, #{object.kind.width - 1}, #{dst}, #{row.variants["ok"].first.width}, #{row.outcome.try(&.width) || 0})) t->pc = #{@cases.size + 1};"
      frame_value(dst, event)
    end

    private def settlement_array?(kind : Kind) : Bool
      kind.static_array.try(&.element.settled?) == true
    end

    private def settlement_index(node : SyntaxNode, list : Value, index : SyntaxNode) : Value
      offset = integer(index)
      layout = list.kind.static_array.not_nil!
      row = layout.element
      output(node, row) do |dst|
        "int i = #{offset}; if (i < 0 || i >= #{layout.length}) { ad_fail(r, AD_INVALID, i); return; } " \
        "#{pack(list)}ad_copy(&t->v[#{dst}], &buffer[i * #{layout.stride_words}], #{row.width});"
      end
    end
  end
end
