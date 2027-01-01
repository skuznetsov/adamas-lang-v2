module AdamasV2
  private class SchedulerProgram
    private RECORD_LOOPS = {"each_line", "each_record", "each_csv_row", "each_line_fragment", "each_record_fragment", "each_csv_fragment"}

    # One fixed buffer per frame. Lexical scopes may forget the position
    # but cannot revive it after any path consumes it or replaces the bytes.
    private record RecordPosition, slot : Int32, source : Int32, loop_head : Int32?, fragment : String?

    private def resume_position(node : SyntaxNode, source : Int32, method : String) : Int32
      binding = @frame.locals[node.name]?
      current = @frame.record_position
      unless binding && binding.owner.same?(@frame) && current && current.slot == binding.slot
        reject(node, "a record position has been consumed, invalidated or captured")
      end
      reject(node, "a record position requires the original descriptor") unless current.source == source
      reject(node, "a record position cannot be reused inside a nested loop") unless current.loop_head == @frame.loop_head
      if current.fragment && current.fragment != method
        reject(node, "a fragment position requires the original framing method")
      end
      current.slot
    end

    # The parser attaches the block to await. Only an immediate statement
    # or its fresh result binding can create the scoped record loan.
    private def awaited_record_call(header : SyntaxNode) : SyntaxNode?
      return unless header.kind.call? && header.name == "await" && !callable_named?("await") &&
                    header.child_count == 1 && header.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
      source = children(header).first
      return unless source.kind.call? && source.name.in?(RECORD_LOOPS) &&
                    source.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      source
    end

    private def iterate_records(header : SyntaxNode, source : SyntaxNode, block : SyntaxNode, tail : Bool, target : SyntaxNode?) : Nil
      if target
        reject(target, "a record position requires a fresh local") unless target.kind.var? && !@frame.locals.has_key?(target.name)
        reject_pattern_write(target)
        reject(target, "a record position cannot escape as a result") if tail
      end
      reject(source, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
      reject(source, "a record loop requires a block") unless block.kind.block?
      reject(source, "cannot replace the buffer while a byte slice is borrowed") if @frame.borrowed?
      method = source.name.not_nil!
      fragment = method.ends_with?("_fragment")
      csv = method.in?("each_csv_row", "each_csv_fragment")
      error = csv ? Kind::CsvError : Kind::RecordError
      item = csv && !fragment ? Kind::CsvRow : Kind::ByteSlice
      reject(source, "a record loop requires the built-in #{error.name}") unless @types[type_key(source, error.name)]? == error
      args = children(source)
      receiver = args.shift
      raw = method.in?("each_record", "each_record_fragment")
      # A fragment continuation already carries the evaluated separator.
      # A whole-record position starts a new frame at a known boundary.
      last = args.last?
      if last && last.kind.var? && (binding = @frame.locals[last.name]?) &&
         binding.kind.in?(Kind::RecordPosition, Kind::FragmentPosition)
        position = args.pop
        continuing = binding.kind == Kind::FragmentPosition
      end
      needs_separator = raw && !continuing
      unless args.size == (needs_separator ? 2 : 1) && read_buffer?(args.first) && !owned_buffer?(args.first)
        reject(source, needs_separator ? "#{source.name} requires a fixed read buffer and a UInt8 separator" : "#{source.name} requires one fixed read buffer")
      end
      base = @frame.slots
      object = expression(receiver)
      reject(receiver, "a record loop requires a descriptor") unless object.kind.descriptor?
      separator = csv ? "AD_CSV" : "-1"
      if needs_separator
        slot = allocate(source)
        value = typed_value(args.last, @types["UInt8"])
        emit(assign_value(slot, value))
        @frame.slots = slot + 1
        separator = "t->v[#{slot}]"
      end
      id = object.descriptor_slot.not_nil!
      # Lower the separator before checking the position. Its evaluation
      # can suspend or invalidate the saved extent through a competing read.
      saved = resume_position(position, id, method) if position
      descriptor_access(receiver, id, false)
      @frame.record_position = nil
      @has_loop = @has_read = true
      position_kind = fragment ? Kind::FragmentPosition : Kind::RecordPosition
      explain_await(header, source, Kind::Task, "io", error, target ? position_kind : Kind::Unit) if @facts
      kind = outcome_type(error, item)
      dst = allocate(source, kind)
      fields = [item]
      if fragment
        @has_fragments = true
        fields << Kind::Bool
        fields << Kind::Bool if csv
        # The outcome holds the borrowed slice and first flag. Reserve
        # the row flag and four scanner words even for line fragments.
        5.times { allocate(source) }
        if saved && continuing
          emit("ad_fragment_resume(t, #{dst}, #{saved});")
        else
          offset = saved ? "t->v[#{saved}]" : "0"
          extent = saved ? "t->v[#{saved + 1}]" : "0"
          emit("ad_fragment_start(t, #{dst}, #{separator}, #{offset}, #{extent});")
        end
        start = reserve
        # Revisit the scanner after a refill, including a parked read.
        @cases[start] = "if (ad_fragment_scan(r, t, #{dst})) t->pc = #{start + 1}; else ad_read_into(r, t, #{object.code}, #{dst}, t->read_capacity, AD_READ_FRAGMENT);"
      else
        @has_record_read = true
        @has_csv = true if csv
        if saved
          emit("t->read_count = t->v[#{saved + 1}]; t->v[#{dst + 3}] = t->v[#{saved}];")
        else
          emit("t->read_count = 0; t->v[#{dst + 3}] = 0;")
        end
        start = @cases.size
        emit("ad_record_next(r, t, #{object.code}, #{dst}, #{separator});")
      end
      eof = reserve
      propagate_join(header, frame_value(dst, kind))
      @frame.record_loop = {source: id, scopes: @frame.scopes.size}
      done, _ = local_loop(start) do
        borrowing_bytes do
          loop_handler(block, dst + 1, fields, start, fragment ? "fragment" : "each")
        end
      end
      @frame.record_loop = nil
      @cases[eof] = "t->pc = t->v[#{dst}] == AD_RECORD_END ? #{done} : #{eof + 1};"
      @frame.slots = base
      if target
        # The fresh binding may overlap the scratch outcome. Copy the
        # offset before the extent. Hide the bytes from ordinary slices.
        slot = allocate(target, position_kind)
        @frame.locals[target.name.not_nil!] = Local.new(slot, position_kind, @frame)
        @frame.record_position = RecordPosition.new(slot, id, @frame.loop_head, fragment ? method : nil)
        if fragment
          emit("ad_fragment_save(t, #{dst}, #{slot});")
        else
          emit("t->v[#{slot}] = t->v[#{dst + 3}]; t->v[#{slot + 1}] = t->read_count; t->read_count = 0;")
        end
      else
        emit("t->read_count = 0;")
      end
      finish("0") if tail
    end

    # Only the immediate row binding can consume its cursor. A nested
    # spawn inherits the name but cannot borrow the parent's storage.
    private def csv_cursor(call : SyntaxNode) : Local?
      return unless call.kind.call? && call.name == "each" && call.child_count > 0 &&
                    call.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      receiver = children(call).first
      return unless receiver.kind.var?
      cursor = @frame.locals[receiver.name]?
      return unless cursor && cursor.kind == Kind::CsvRow
      reject(receiver, "a CSV row cannot be captured by another task") unless cursor.owner.same?(@frame)
      cursor
    end

    private def iterate_csv_fields(call : SyntaxNode, block : SyntaxNode, cursor : Local, tail : Bool) : Nil
      reject(call, "row.each takes a block and no arguments") unless call.child_count == 1 && block.kind.block?
      reject(call, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
      base = @frame.slots
      field = allocate(block, Kind::ByteSlice)
      start = reserve
      done, _ = local_loop(start) do
        loop_handler(block, field, [Kind::ByteSlice], start, "each")
      end
      @cases[start] = "t->pc = ad_csv_field(r, t, #{cursor.slot}, #{field}) ? #{start + 1} : #{done};"
      @frame.slots = base
      finish("0") if tail
    end
  end
end
