module AdamasV2
  private class SchedulerProgram
    @has_buffer_pairs = false
    @has_encoder = false

    def self.buffer_pair_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.name.in?("encode", "encode_into", "copy", "copy_into") &&
        node.call_form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized)
    end

    # The receiver has already been evaluated. It may have suspended or
    # moved the destination, so check the live owner and loans only now.
    private def buffer_pair(node : SyntaxNode, receiver : SyntaxNode, source : Value, args : Array(SyntaxNode), allow_outcome : Bool) : Value
      operation = node.name.not_nil!
      text = operation.in?("encode", "encode_into")
      owned = operation.in?("encode", "copy")
      if text
        reject(receiver, "#{operation} requires a String") unless source.kind == @types["String"]
        size = decoded_string(receiver).bytesize if receiver.kind.string_literal?
        @has_encoder = true
      else
        unless source.kind.indexed? && !source.kind.fields.empty? && source.kind.fields.all? { |field| field == @types["UInt8"] }
          reject(receiver, "#{operation} requires an initialized UInt8 array or tuple")
        end
        size = source.words.size
      end

      if owned
        reject(node, "#{operation} takes no arguments") unless args.empty?
        prepare_owned(node, allow_outcome)
        capacity = size ? HeapCapacity.new(Math.max(1, size)) : HeapCapacity.new(encoded: true)
        heap_allocation(node, capacity, operation)
        outcome = outcome_type(Kind::AllocationError, Kind::OwnedBytes)
      else
        reject(node, "#{operation} requires match or try") unless allow_outcome
        unless args.size == 1 && read_buffer?(args.first) && !@frame.helper_return && !@borrowed_input
          reject(node, "#{operation} requires one task-local byte buffer")
        end
        reject(node, "cannot replace the buffer while a byte slice is borrowed") if @frame.borrowed?
        unless @types[type_key(node, Kind::BufferError.name)]? == Kind::BufferError
          reject(node, "#{operation} requires the built-in BufferError")
        end
        outcome = outcome_type(Kind::BufferError)
      end
      @has_buffer_pairs = true
      if facts = @facts
        facts.buffer_sites[facts.location(node)] = {operation, size}
      end
      output(node, outcome) do |dst|
        if text
          "ad_encode(r, t, #{source.code}, #{owned ? 1 : 0}, #{dst});"
        else
          String.build do |io|
            emit_buffer_write(io, source.words.size, owned ? "1" : "0", dst.to_s) do
              source.words.each_with_index { |word, i| io << "p[#{i}] = (uint8_t)(#{word}); " }
            end
          end
        end
      end
    end

    # No program pointer or literal text crosses a task boundary. Emit only
    # numeric bytes, once per decoded identity, with no implicit terminator.
    private def emit_encoder(io : IO) : Nil
      io << "static void ad_encode(ad_run *r, ad_task *t, int id, int owned, int dst) {\n  switch (id) {\n"
      @strings.each do |value, id|
        io << "  case #{id}: "
        emit_buffer_write(io, value.bytesize, "owned", "dst") do
          value.to_slice.each_with_index { |byte, i| io << "p[#{i}] = #{byte}; " }
        end
        io << " return;\n"
      end
      io << "  default: ad_fail(r, AD_INVALID, id);\n  }\n}\n"
    end

    # Keep even a constant copy inside the no-alloc object proof. A volatile
    # byte destination prevents lowering a sequence to an external memcpy.
    private def emit_buffer_write(io : IO, size : Int32, owned : String, dst : String, &) : Nil
      io << "{ volatile uint8_t *p = ad_buffer_begin(r, t, #{size}, #{owned}, #{dst}); if (p) { "
      yield
      io << "t->read_count = #{size}; } }"
    end
  end
end
