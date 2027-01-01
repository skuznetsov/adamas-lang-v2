module AdamasV2
  private class SchedulerProgram
    private def local(node : SyntaxNode) : Value
      binding = @frame.locals[node.name]?
      reject(node, "unknown or uninitialized scheduled local '#{node.name}'") unless binding
      if binding.kind.owns_buffer?
        owner_place(node)
        reject(node, "an owned buffer cannot be copied or escape, use move or slice")
      end
      reject(node, "a task-local read buffer cannot be copied or captured") if binding.kind == Kind::ReadBuffer
      reject(node, "a byte slice cannot escape or be copied as a value") if binding.kind == Kind::ByteSlice
      reject(node, "a record position cannot escape, be copied or captured") if binding.kind.in?(Kind::RecordPosition, Kind::FragmentPosition)
      reject(node, "a CSV row cursor cannot escape or be copied, use row.each") if binding.kind == Kind::CsvRow
      slot = binding.slot if binding.kind.descriptor?
      if slot && @frame.moved.includes?(slot)
        reject(node, "a moved descriptor cannot be used again")
      end
      frame_value(binding.slot, binding.kind).copy_with(launch: binding.launch)
    end

    private def typed_value(node : SyntaxNode, kind : Kind) : Value
      coerce(node, expression(node), kind)
    end

    private def integer(node : SyntaxNode) : String
      typed_value(node, Kind::Int).code
    end

    private def condition(node : SyntaxNode) : String
      typed_value(node, Kind::Bool).code
    end

    private def output(node : SyntaxNode, kind : Kind = Kind::Int, & : Int32 -> String) : Value
      dst = allocate(node, kind)
      emit(yield dst)
      frame_value(dst, kind)
    end

    private def local_output(node : SyntaxNode, index_slot : Int32? = nil, *, advance : PrefixAdvance? = nil, & : Int32, Bool -> String) : Value
      dst = allocate(node)
      fact = PrefixRead.new(index_slot, dst) if index_slot
      fact = PrefixIncrement.new(advance.index, dst) if advance
      emit_local(dst, prefix: fact) { |private_step| yield dst, private_step }
      frame_value(dst, Kind::Int)
    end

    private def effect(action : String) : Value
      emit(action)
      Value.new("0", Kind::Unit)
    end

    # Only the immediate producer under try receives the vacant slot.
    # Evaluating its arguments must never inherit that destination.
    private def expression(node : SyntaxNode, *, allow_outcome = false, bind_owner = false, refill : Int32? = nil) : Value
      args = children(node)
      case node.kind
      when .var?
        if bindings = @elision.try(&.bindings)
          return bindings[node.name.not_nil!]
        end
        return local(node)
      when .number_literal?
        return number_value(node)
      when .string_literal?, .char_literal?
        return text_value(node)
      when .is_a_predicate?, .nil_predicate?
        return type_test(node, expression(args.first))
      when .nil_literal?
        return Value.new("0", @types["Nil"])
      when .tuple_literal?
        values = args.map { |arg| expression(arg) }
        return Value.new(values.flat_map(&.words), tuple_type(node, values.map(&.kind)))
      when .variant_application?
        return variant_value(node, args.shift, args)
      when .path?
        return variant_value(node, node, [] of SyntaxNode)
      when .bool_literal?
        return Value.new(node.value == "true" ? "1" : "0", Kind::Bool)
      when .expressions_paren?
        return expression(args.first, allow_outcome: allow_outcome, bind_owner: bind_owner, refill: refill) if args.size == 1
      when .try_propagation?
        result = propagate_join(node, expression(args.first, allow_outcome: true, refill: refill))
        if result.kind == Kind::OwnedBytes
          reject(node, "try on an owned buffer requires a fresh local") unless bind_owner
          return result.copy_with(owner_slots: [reserve_owner(node, refill)])
        end
        return result
      when .not?
        return Value.new("(!#{condition(args.first)})", Kind::Bool)
      when .and?, .or?
        lhs = condition(args.first)
        dst = allocate(node)
        branch = reserve
        @frame.depth += 1
        rhs = condition(args.last)
        @frame.depth -= 1
        emit_local(dst, checked: false) { "t->v[#{dst}] = #{rhs};" }
        test = node.kind.and? ? "t->v[#{dst}]" : "!t->v[#{dst}]"
        local_branch(branch, test, branch + 1, @cases.size, {dst, lhs})
        return Value.new("t->v[#{dst}]", Kind::Bool)
      when .call_with_block?
        call, block = args
        if awaited_record_call(call) || (call.kind.call? && call.name.in?(RECORD_LOOPS) &&
           call.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized))
          reject(call, "a record loop requires a try await statement with a block")
        end
        if call.name == "spawn" && call.child_count == 0 && call.call_form.in?(CallForm::Implicit, CallForm::ParenthesizedDirect) &&
           block.kind.block? && block.block_parameters.empty?
          return spawn_block(block)
        end
        if call.name == "then" && call.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
          reject(call, "Task.then requires an enclosing task scope") if @frame.scopes.empty?
          params = block.block_parameters
          unless call.child_count == 1 && block.kind.block? && params.size == 1 && !params.first.tuple? && !params.first.discard?
            reject(node, "Task.then requires one named block parameter and no arguments")
          end
          source = expression(children(call).first)
          reject(call, "Task.then requires a task receiver") unless source.kind.task?
          return spawn_block(block, source)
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
          if helper = helper_scope[node.name]?
            return call_sync_helper(node, helper, args, allow_outcome)
          end
          return spawn_worker(args.first) if node.name == "spawn" && args.size == 1
          return spawn_worker(node, direct: true) if worker_scope[node.name]?.try(&.async?)
          # Contextual only. A declared worker or export named await must
          # never silently turn an ordinary call into a scheduler operation.
          if node.name == "await" && !callable_named?("await")
            reject(node, "await requires exactly one task") unless args.size == 1
            operand = args.first
            if self.class.buffer_transfer_call?(operand)
              return owned_read(node, operand, allow_outcome, refill) if operand.name.in?("read", "read_exactly")
              return write_all(node, operand, allow_outcome) if operand.name == "write_all"
              return read_into(node, operand, allow_outcome)
            end
            if (plan = @elision) && (!plan.parallel? || plan.bindings || plan.sites.includes?(operand.ref))
              if @facts
                explain_await(node, operand, worker_scope[operand.name].task, plan.parallel? ? "private" : "serial")
              end
              return inline_await(operand, plan)
            end
            task = expression(operand)
            explain_await(node, operand, task.kind, "retained") if @facts
            return await_task(node, task, allow_outcome)
          end
          if node.name.in?("format", "format_into") && !callable_named?(node.name.not_nil!)
            return format_call(node, args, allow_outcome, refill)
          end
          return parse_number(node, args, allow_outcome) if parser_call?(node)
          if node.name == "sleep_ms" && args.size == 1
            ms = timeout(args.first)
            return effect("ad_sleep(r, t, #{ms});")
          end
          return effect("") if node.name == "yield_now" && args.empty?
          reject_hidden_worker(node)
          reject_hidden_sync_helper(node)
        when CallForm::IndexWrite
          reject(node, "a byte slice is read-only") if slice_operand?(args.first)
        when CallForm::IndexRead
          if node.name == "[]" && args.size == 2
            if slice_operand?(args.first)
              return slice_index(node, args.first, args.last)
            end
            if readable_buffer?(args.first)
              index = integer(args.last)
              # The index can launch a worker that takes this owner.
              if slot = buffer_slot(args.first)
                # The private prefix loop assumes one immutable backing.
                return output(node) { |dst| "#{select_owner(slot)}ad_buffer_get(r, t, #{index}, #{dst});" }
              end
              return local_output(node, prefix_slot(args.last)) do |dst, private_step|
                # The allocated word is in range. Expose its literal operand
                # to the private loop so a promoted destination stays local.
                if private_step
                  "ad_buffer_load(r, t, #{index}, &t->v[#{dst}]);"
                else
                  "ad_buffer_get(r, t, #{index}, #{dst});"
                end
              end
            end
            value = expression(args.first)
            index = args.last.integer_literal.try(&.int32_value)
            if !index && settlement_array?(value.kind)
              return settlement_index(node, value, args.last)
            end
            reject(node, "scheduled indexing requires a tuple or static array and a constant Int32") unless value.kind.indexed? && index
            return project_field(node, value, index)
          end
        when CallForm::Receiver, CallForm::ReceiverParenthesized
          return receiver_call(node, args.shift, args, allow_outcome, bind_owner, refill)
        end
      end
      unproven(node, "unverified expression '#{node.name || node.kind}'") if @no_alloc
      reject(node, "unsupported scheduled expression '#{node.name || node.kind}'")
    end

    private def arithmetic(node : SyntaxNode, a : Value, b : Value, advance : PrefixAdvance? = nil) : Value
      op = node.name
      if op.in?("==", "!=") && a.kind != b.kind
        if !a.kind.alternatives.empty?
          b = coerce(node, b, a.kind)
        elsif !b.kind.alternatives.empty?
          a = coerce(node, a, b.kind)
        end
      end
      if op.in?("==", "!=") && a.kind == b.kind && !a.kind.unit? && !a.kind.descriptor? && !a.kind.task? && !a.kind.channel?
        # Every value has canonical words, including inactive enum padding.
        comparison = a.words.zip(b.words).map { |x, y| "((#{x}) #{op} (#{y}))" }
        return Value.new("(#{comparison.join(op == "==" ? " && " : " || ")})", Kind::Bool)
      end
      unless a.kind.int? && b.kind.int?
        reject(node, "scheduled arithmetic requires Int32 operands")
      end
      case op
      when "==", "!=", "<", "<=", ">", ">="
        Value.new("(#{a.code} #{op} #{b.code})", Kind::Bool)
      when "+", "-", "*"
        builtin = {"+" => "add", "-" => "sub", "*" => "mul"}[op]
        local_output(node, advance: advance) do |dst, private_step|
          # Keep the sticky error helper, but avoid saving live loop
          # registers across a cold call on every private span entry.
          hint = private_step ? "[[clang::always_inline]] " : ""
          "if (__builtin_#{builtin}_overflow(#{a.code}, #{b.code}, &t->v[#{dst}])) #{hint}ad_fail(r, AD_OVERFLOW, 0);"
        end
      else
        reject(node, "unsupported scheduled operator '#{op}'")
      end
    end

    # Prefix await and untimed .join share every suspension and observation
    # step. The evaluated operand may itself have suspended (e.g. receive).
    private def await_task(node : SyntaxNode, task : Value, allow_outcome : Bool) : Value
      reject(node, "await requires a task handle") unless task.kind.task?
      heap_join(task)
      if failure = task.kind.failure
        reject(node, "a fallible #{node.name} requires match or try") unless allow_outcome
        return join_outcome(node, task.code, failure, task.kind.result_type)
      end
      success = task.kind.result_type
      output(node, success) { |dst| "ad_join(r, t, #{task.code}, #{dst}, #{success.width}, -1);" }
    end

    private def receiver_call(node : SyntaxNode, receiver : SyntaxNode, args : Array(SyntaxNode), allow_outcome : Bool, bind_owner : Bool, refill : Int32?) : Value
      if node.name == "new" && path?(receiver, "ByteBuffer") && builtin_byte_type?("ByteBuffer")
        return owned_new(node, args, allow_outcome, refill)
      end
      if args.empty? && node.name.in?("size", "capacity") && readable_buffer?(receiver)
        field = node.name == "size" ? "read_count" : "read_capacity"
        return output(node) { |dst| "#{select_owner(buffer_slot(receiver))}t->v[#{dst}] = t->#{field};" }
      end
      if node.name.in?("split", "lines") && slice_operand?(receiver)
        reject(node, "a byte iterator requires an immediate each block")
      end
      if node.name == "size" && args.empty? && slice_operand?(receiver)
        return Value.new(byte_slice(receiver).words[1], Kind::Int)
      end
      if (receiver.kind.generic_application? || receiver.kind.path?) && node.name == "new"
        kind = resolve_type(receiver, allow_owner: bind_owner)
        return construct_owner(node, kind, args) if kind.owns_buffer?
        if element = kind.element
          reject(node, "expected Channel(T).new with optional capacity") unless args.size <= 1
          capacity = args.empty? ? "0" : integer(args.first)
          count = args.empty? ? 0 : args.first.integer_literal.try(&.int32_value)
          @storage.body.channel(@cases.size, element.width, count)
          return output(node, kind) { |dst| "ad_channel_new(r, t, #{capacity}, #{transport(element)}, #{dst});" }
        end
        if args.size == 1 && (layout = kind.static_array)
          fill = typed_value(args.first, layout.element)
          return Value.new(fill.words * layout.length, kind)
        end
        reject(node, "expected a scheduled field constructor") if kind.indexed? || kind.fields.empty?
        value = Value.new(arguments(node, kind.fields, args), kind)
        @record_operations << node.ref if kind.plain_record?
        return value
      end
      if path?(receiver, "Task")
        return first_success(node, args, allow_outcome) if node.name == "first_success"
        return all_settled(node, args) if node.name == "all_settled"
        return as_completed(node, args) if node.name == "as_completed"
      end
      if path?(receiver, "Channel")
        if node.name == "selected" && args.empty?
          return output(node) { |dst| "t->v[#{dst}] = t->selected;" }
        end
        if node.name.in?("select", "select_for")
          timed = node.name == "select_for"
          reject(node, "Channel.select_for requires milliseconds, fallback and channels") if timed && args.size < 3
          ms = timed ? timeout(args.shift) : nil
          fallback = timed ? expression(args.shift) : nil
          reject(node, "a receive choice requires 1..8 channels") unless args.size.in?(1..8)
          channels = args.map { |arg| expression(arg) }
          kind = channels.first.kind
          element = kind.element
          reject(node, "a receive choice requires channels of the same type") unless element && channels.all? { |channel| channel.kind == kind }
          fallback = coerce(node, fallback, element) if fallback
          return receive(node, element, channels.map(&.code), ms, fallback, false)
        end
        reject(node, "unknown scheduled Channel operation")
      end
      if args.empty? && (place = owner_place(node))
        reject(node, "an owned field cannot be copied, use move or read it directly") if place.kind.owns_buffer?
        return frame_value(place.base, place.kind)
      end
      object = expression(receiver)
      if row = object.kind.completion_row
        return completion_read(node, receiver, object, row, args)
      end
      if node.name == "size" && args.empty? && (layout = object.kind.static_array)
        return Value.new(layout.length.to_s, Kind::Int)
      end
      id = object.code
      if args.empty? && (index = object.kind.readers[node.name]?)
        check_visible_types(node, @reader_types[{object.kind, node.name.not_nil!}]?)
        @record_operations << node.ref if object.kind.plain_record?
        return project_field(node, object, index)
      end
      if self.class.buffer_pair_call?(node)
        return buffer_pair(node, receiver, object, args, allow_outcome, refill)
      end
      case object.kind
      when .channel?
        element = object.kind.element.not_nil!
        case node.name
        when "send", "send_for"
          timed = node.name == "send_for"
          reject(node, "expected a message and optional timeout") unless args.size == (timed ? 2 : 1)
          value = typed_value(args.first, element)
          ms = timed ? timeout(args.last) : nil
          prefix = "#{guard_timeout(ms)}#{pack(value)}ad_send(r, t, #{id}, #{transport(element)}, buffer, #{ms || -1}, "
          return output(node, Kind::Bool) { |dst| "#{prefix}#{dst});" } if timed
          return effect("#{prefix}-1);")
        when "receive"
          return receive(node, element, [id], nil, nil, false) if args.empty?
        when "receive_or"
          return receive(node, element, [id], nil, typed_value(args.first, element), true) if args.size == 1
        when "receive_for"
          return receive(node, element, [id], timeout(args.first), typed_value(args.last, element), false) if args.size == 2
        when "close"
          return effect("ad_close(r, #{id});") if args.empty?
        end
      when .task?
        return await_task(node, object, allow_outcome) if node.name == "join" && args.empty?
        if object.kind.failure && node.name.in?("join", "join_for")
          reject(node, "fallible tasks require an untimed join")
        end
        if node.name == "join_for" && args.size == 2
          ms = timeout(args.first)
          success = object.kind.result_type
          fallback = typed_value(args.last, success)
          # A successful join overwrites the snapshot. Timeout leaves it intact.
          return output(node, success) do |dst|
            "#{guard_timeout(ms)}#{assign_value(dst, fallback)}ad_join(r, t, #{id}, #{dst}, #{success.width}, #{ms});"
          end
        end
        return effect("ad_cancel(r, t, #{id});") if node.name == "cancel" && args.empty?
      when .descriptor?
        if node.name.in?(RECORD_LOOPS)
          reject(node, "a record loop requires a try await statement with a block")
        end
        write = node.name == "await_write" && args.size == 2
        if write || (node.name == "await_bytes" && args.size == 1)
          value = integer(args.first) if write
          width = integer(args.last)
          # Evaluating either argument may suspend or transfer this slot.
          descriptor_access(receiver, object.descriptor_slot.not_nil!, write)
          if write
            @has_write = true
            return output(node) { |dst| "ad_write(r, t, #{id}, #{value}, #{width}, #{dst});" }
          end
          @has_read = true
          return output(node) { |dst| "ad_read(r, t, #{id}, #{width}, #{dst});" }
        end
      else
      end
      reject(node, "invalid scheduled receiver or arguments for '#{node.name}'")
    end

    private def descriptor_access(node : SyntaxNode, slot : Int32, write : Bool) : Nil
      @frame.record_position = nil if !write && slot == @frame.record_position.try(&.source)
      reject(node, "cannot read the descriptor inside its record loop") if !write && slot == @frame.record_loop.try(&.[:source])
      reject(node, "a moved descriptor cannot be used again") if @frame.moved.includes?(slot)
      @frame.used << slot
      key = {@worker_ref, slot}
      @access[key] = (@access[key]? || 0) | (write ? 2 : 1)
    end

    private def guard_timeout(ms : String?) : String
      ms ? "if ((#{ms}) < 0) { ad_fail(r, AD_INVALID, 0); return; } " : ""
    end

    private def timeout(node : SyntaxNode) : String
      @has_timer = true unless node.integer_literal.try(&.int32_value) == 0
      integer(node)
    end

    private def receive(node : SyntaxNode, kind : Kind, ids : Array(String), ms : String?, fallback : Value?, or_closed : Bool) : Value
      output(node, kind) do |dst|
        prefix = fallback ? pack(fallback) : ""
        "#{guard_timeout(ms)}#{prefix}ad_recv(r, t, (const int[]){#{ids.join(", ")}}, #{ids.size}, #{transport(kind)}, #{dst}, #{ms || -1}, #{fallback ? "buffer" : "NULL"}, #{or_closed ? "AD_RECV_OR" : "AD_RECV_STRICT"});"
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

    private def spawn_block(block : SyntaxNode, source : Value? = nil) : Value
      @has_spawn = true
      parent = @frame
      entry = reserve
      @storage.body.launch(entry)
      launch = heap_launch(entry, block.ref)
      @frame = Frame.new(parent.locals.dup, parent.slots)
      @frame.heap = @heap_analysis.try(&.body(block.ref))
      @frame.moved = parent.moved.dup
      if source
        # Registration snapshots the receiver and all captures once. Only
        # the child waits, retrying the same step until the source settles.
        @has_continuation = true
        @frame.typed_result = true
        @frame.failure = source.kind.failure
        success = @frame.result_type = source.kind.result_type
        slot = allocate(block, success)
        @frame.locals[block.block_parameters.first.name] = Local.new(slot, success)
        width = source.kind.failure.try(&.width) || 0
        @storage.frame(width + 1) # ad_then reserves space for an outcome tag.
        @cases << "ad_then(r, t, #{source.code}, #{slot}, #{success.width}, #{width}, #{@cases.size + 1});"
      end
      statements(children(block).flat_map { |part| sequence(part) }, true, block)
      transfer = @frame.used
      @frame = parent
      mask = move_mask(block, transfer)
      dst = allocate(block)
      @cases[entry] = "t->pc = #{@cases.size}; ad_spawn(r, t, #{entry + 1}, #{dst}, #{mask});"
      Value.new("t->v[#{dst}]", source.try(&.kind) || Kind::Task).copy_with(launch: launch)
    end

    private def spawn_worker(call : SyntaxNode, *, direct = false) : Value
      worker = worker_scope[call.name]?
      if direct
        reject(call, "an async call requires an enclosing task scope") if @frame.scopes.empty?
      elsif worker.try(&.async?)
        reject(call, "an async call already starts a task, remove spawn")
      end
      @has_spawn = true
      reject(call, "a #{helper_label} cannot be spawned") if helper_scope.has_key?(call.name)
      reject_hidden_worker(call) unless worker
      unless call.kind.call? && call.call_form == CallForm::ParenthesizedDirect && worker && call.child_count == worker.params.size
        reject(call, "an async call requires parentheses and matching arguments") if direct
        reject(call, "spawn requires a declared worker with matching arguments")
      end
      check_signature_visibility(call, worker)
      # An omitted entry must have no materialized call sites.
      raise ElisionFallback.new(:MaterializedWorker, "the candidate still needs a materialized worker entry") if worker.entry < 0
      transfer = [] of Int32
      moved = [] of Int32
      formal = 0
      args = children(call).map_with_index do |arg, index|
        kind = worker.params[index][1]
        if kind.owns_buffer?
          formal += kind.width
          next move_words(arg, kind, moved, transfer: true)
        end
        value = typed_value(arg, kind)
        if kind.descriptor?
          slot = value.descriptor_slot.not_nil!
          transfer << slot
          @sources[{worker.node.ref, formal}] << {@worker_ref, slot}
        end
        formal += kind.width
        value.words
      end.flatten
      mask = move_mask(call, transfer)
      @storage.body.launch(@cases.size, worker.node.ref)
      launch = heap_launch(@cases.size, worker.node.ref, call, moved)
      result = output(call, worker.task) do |dst|
        setup = args.map_with_index { |arg, index| "r->tasks[t->v[#{dst}]].v[#{index}] = #{arg};" }.join(" ")
        # Keep ownership in the parent until the launch succeeds. No
        # dispatch can intervene between admission and this handoff.
        unless moved.empty?
          setup += " static const uint8_t sources[] = {#{moved.join(", ")}};"
          setup += " ad_owned_transfer(r, t, t->v[#{dst}], sources, #{moved.size});"
        end
        "ad_spawn(r, t, #{worker.entry}, #{dst}, #{mask}); if (!r->error) { #{setup} }"
      end
      @frame.owners.reject! { |region| !region.vacant && moved.includes?(region.slot) } unless moved.empty?
      result.copy_with(launch: launch)
    end
  end
end
