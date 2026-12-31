module AdamasV2
  private class SchedulerProgram
    private RECORD_LOOPS = {"each_line", "each_record", "each_csv_row"}

    # The parser attaches the block to await. Only the entire immediate
    # statement can create a loan. There is no storable stream iterator.
    private def awaited_record_call(header : SyntaxNode) : SyntaxNode?
      return unless header.kind.call? && header.name == "await" && !callable_named?("await") &&
                    header.child_count == 1 && header.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
      source = children(header).first
      return unless source.kind.call? && source.name.in?(RECORD_LOOPS) &&
                    source.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
      source
    end

    private def iterate_records(header : SyntaxNode, source : SyntaxNode, block : SyntaxNode, tail : Bool) : Nil
      reject(source, "scheduled functions must produce #{@frame.result_type}") if tail && @frame.typed_result?
      reject(source, "a record loop requires a block") unless block.kind.block?
      reject(source, "cannot replace the buffer while a byte slice is borrowed") if @frame.borrowed?
      csv = source.name == "each_csv_row"
      error = csv ? Kind::CsvError : Kind::RecordError
      item = csv ? Kind::CsvRow : Kind::ByteSlice
      reject(source, "a record loop requires the built-in #{error.name}") unless @types[type_key(source, error.name)]? == error
      args = children(source)
      receiver = args.shift
      raw = source.name == "each_record"
      unless args.size == (raw ? 2 : 1) && read_buffer?(args.first) && !owned_buffer?(args.first)
        reject(source, raw ? "each_record requires a fixed read buffer and a UInt8 separator" : "#{source.name} requires one fixed read buffer")
      end
      base = @frame.slots
      object = expression(receiver)
      reject(receiver, "a record loop requires a descriptor") unless object.kind.descriptor?
      separator = csv ? "AD_CSV" : "-1"
      if raw
        slot = allocate(source)
        value = typed_value(args.last, @types["UInt8"])
        emit(assign_value(slot, value))
        @frame.slots = slot + 1
        separator = "t->v[#{slot}]"
      end
      id = object.descriptor_slot.not_nil!
      descriptor_access(receiver, id, false)
      @has_loop = @has_read = @has_record_read = true
      @has_csv = true if csv
      explain_await(header, source, Kind::Task, "io", error, Kind::Unit) if @facts
      # On success the padding word is the next unread offset. EOF exits
      # before propagation. All other errors follow the normal try path.
      kind = outcome_type(error, item)
      dst = allocate(source, kind)
      emit("t->read_count = 0; t->v[#{dst + 3}] = 0;")
      start = @cases.size
      emit("ad_record_next(r, t, #{object.code}, #{dst}, #{separator});")
      eof = reserve
      propagate_join(header, frame_value(dst, kind))
      @frame.record_loop = {source: id, scopes: @frame.scopes.size}
      done = local_loop(start) do
        borrowing_bytes do
          loop_handler(block, dst + 1, [item], start, "each")
        end
      end
      @frame.record_loop = nil
      @cases[eof] = "t->pc = t->v[#{dst}] == AD_RECORD_END ? #{done} : #{eof + 1};"
      emit("t->read_count = 0;")
      @frame.slots = base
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
      done = local_loop(start) do
        loop_handler(block, field, [Kind::ByteSlice], start, "each")
      end
      @cases[start] = "t->pc = ad_csv_field(r, t, #{cursor.slot}, #{field}) ? #{start + 1} : #{done};"
      @frame.slots = base
      finish("0") if tail
    end
  end
end
