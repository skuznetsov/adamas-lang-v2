module AdamasV2
  private class SchedulerProgram
    # A settlement is a value snapshot. It carries neither a task handle
    # nor a reference to a frame that might be recycled after scope exit.
    private def settlement_type(error : Kind?) : Kind
      key = "<settled:#{error}>"
      @types[key] ||= begin
        variants = {"ok" => [Kind::Int]}
        variants["error"] = [error] if error
        variants["cancelled"] = [] of Kind
        Kind.new(key, 1 + (error.try(&.width) || 1), variants: variants, outcome: error, settled: true)
      end
    end

    private def all_settled(node : SyntaxNode, args : Array(SyntaxNode)) : Value
      reject(node, "Task.all_settled requires an enclosing task scope") if @frame.scopes.empty?
      tasks = args.map { |arg| expression(arg) }
      if tasks.size == 1 && tasks.first.kind.indexed?
        list = tasks.first
        tasks = list.kind.fields.map_with_index { |_, index| project_field(node, list, index) }
      end
      task = tasks.first?.try(&.kind)
      unless task && task.task? && tasks.all? { |item| item.kind == task }
        reject(node, "Task.all_settled requires a nonempty list of tasks of the same type")
      end
      row = settlement_type(task.failure)
      array = fixed_array(node, row, tasks.size)
      dst = allocate(node, array)
      @has_settlement = true
      ids = tasks.map(&.code).join(", ")
      # An incomplete batch parks on its first live member. Retrying this
      # step reuses the already evaluated handles without spawning again.
      @cases << "if (ad_all_settled(r, t, (const int[]){#{ids}}, #{tasks.size}, #{dst}, #{task.failure.try(&.width) || 0})) t->pc = #{@cases.size + 1};"
      frame_value(dst, array)
    end

    private def settlement_array?(kind : Kind) : Bool
      kind.indexed? && kind.name.starts_with?("StaticArray(") && kind.fields.first.settled?
    end

    private def settlement_index(node : SyntaxNode, list : Value, index : SyntaxNode) : Value
      offset = integer(index)
      row = list.kind.fields.first
      output(node, row) do |dst|
        "int i = #{offset}; if (i < 0 || i >= #{list.kind.fields.size}) { ad_fail(r, AD_INVALID, i); return; } " \
        "#{pack(list)}ad_copy(&t->v[#{dst}], &buffer[i * #{row.width}], #{row.width});"
      end
    end
  end
end
