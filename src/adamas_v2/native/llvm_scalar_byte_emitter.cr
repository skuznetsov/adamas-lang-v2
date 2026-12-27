module AdamasV2
  private class ScalarLLVMEmitter
    private def emit_byte_count_from_uint64(node : ScalarNode) : String
      child = node.children.first
      unless @tree.value_type(child).u_int64?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "ByteCountFromUInt64 requires a UInt64 child")
      end
      emit_value(child).not_nil!
    end

    private def emit_borrowed_bytes_start(node : ScalarNode) : String
      emit_borrowed_view(node.children.first)
      "0"
    end

    private def emit_borrowed_bytes_size(node : ScalarNode) : String
      view = emit_borrowed_view(node.children.first, remainder: true)
      result = temp
      @lines << "  #{result} = extractvalue { ptr, i64 } #{view}, 1"
      result
    end

    private def emit_borrowed_bytes_null(node : ScalarNode) : String
      view = emit_borrowed_view(node.children.first)
      pointer = temp
      @lines << "  #{pointer} = extractvalue { ptr, i64 } #{view}, 0"
      result = temp
      @lines << "  #{result} = icmp eq ptr #{pointer}, null"
      result
    end

    private def emit_borrowed_view(ref : NodeRef, *, remainder : Bool = false) : String
      type = @tree.value_type(ref)
      unless type.borrowed_bytes? || (remainder && type.byte_remainder?)
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "borrowed byte intrinsic requires a BorrowedBytes value")
      end
      emit_value(ref).not_nil!
    end

    private def emit_borrowed_read_u16_be(node : ScalarNode) : String
      view_ref, offset_ref, variant = node.children
      unless @tree.value_type(offset_ref).byte_offset? && @tree.resolve(variant).kind.failure_variant? && @tree.failure_type.try { |type| type.int32? || type.enum_value? }
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "fallible byte read requires an offset and a declared error")
      end

      view = emit_borrowed_view(view_ref)
      offset = emit_value(offset_ref).not_nil!
      error = emit_value(variant).not_nil!
      data = temp
      extent = temp
      @lines << "  #{data} = extractvalue { ptr, i64 } #{view}, 0"
      @lines << "  #{extent} = extractvalue { ptr, i64 } #{view}, 1"

      is_null = temp
      offset_in_extent = temp
      invalid = temp
      @lines << "  #{is_null} = icmp eq ptr #{data}, null"
      @lines << "  #{offset_in_extent} = icmp ule i64 #{offset}, #{extent}"
      @lines << "  #{invalid} = xor i1 #{offset_in_extent}, true"
      invalid_or_null = temp
      unrepresentable = temp
      outside = temp
      @lines << "  #{unrepresentable} = icmp ugt i64 #{offset}, #{Int64::MAX - 1}"
      @lines << "  #{outside} = or i1 #{unrepresentable}, #{invalid}"
      @lines << "  #{invalid_or_null} = or i1 #{is_null}, #{outside}"

      label_id = @next_label
      @next_label += 1
      remaining_label = "bytes.remaining.#{label_id}"
      read_label = "bytes.read.#{label_id}"
      failure_label = "bytes.failure.#{label_id}"
      @lines << "  br i1 #{invalid_or_null}, label %#{failure_label}, label %#{remaining_label}"

      emit_label(remaining_label)
      remaining = temp
      enough_bytes = temp
      @lines << "  #{remaining} = sub i64 #{extent}, #{offset}"
      @lines << "  #{enough_bytes} = icmp uge i64 #{remaining}, 2"
      @lines << "  br i1 #{enough_bytes}, label %#{read_label}, label %#{failure_label}"

      emit_label(failure_label)
      emit_store(@tree.failure_type.not_nil!, error, "%error")
      emit_typed_failure_exit

      emit_label(read_label)
      first_pointer = temp
      @lines << "  #{first_pointer} = getelementptr i8, ptr #{data}, i64 #{offset}"
      emit_load_u16_be(first_pointer)
    end

    # Reads two bytes and stores the rest of the view, or returns the error.
    private def emit_take_u16_be(node : ScalarNode) : String
      view_ref, variant = node.children
      unless @tree.resolve(variant).kind.failure_variant? && @tree.failure_type.try { |type| type.int32? || type.enum_value? }
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "take_u16_be requires a declared error")
      end

      view = emit_borrowed_view(view_ref, remainder: true)
      error = emit_value(variant).not_nil!
      data = temp
      extent = temp
      too_short = temp
      @lines << "  #{data} = extractvalue { ptr, i64 } #{view}, 0"
      @lines << "  #{extent} = extractvalue { ptr, i64 } #{view}, 1"
      @lines << "  #{too_short} = icmp ult i64 #{extent}, 2"
      unavailable = too_short
      # A remainder exists only after a take that checked its view for null.
      unless @tree.value_type(view_ref).byte_remainder?
        is_null = temp
        unavailable = temp
        @lines << "  #{is_null} = icmp eq ptr #{data}, null"
        @lines << "  #{unavailable} = or i1 #{is_null}, #{too_short}"
      end

      label_id = @next_label
      @next_label += 1
      take_label = "bytes.take.#{label_id}"
      failure_label = "bytes.failure.#{label_id}"
      @lines << "  br i1 #{unavailable}, label %#{failure_label}, label %#{take_label}"

      emit_label(failure_label)
      emit_store(@tree.failure_type.not_nil!, error, "%error")
      emit_typed_failure_exit

      emit_label(take_label)
      if slot = node.local_slot
        rest_data = temp
        rest_extent = temp
        with_data = temp
        rest = temp
        @lines << "  #{rest_data} = getelementptr i8, ptr #{data}, i64 2"
        @lines << "  #{rest_extent} = sub i64 #{extent}, 2"
        @lines << "  #{with_data} = insertvalue { ptr, i64 } undef, ptr #{rest_data}, 0"
        @lines << "  #{rest} = insertvalue { ptr, i64 } #{with_data}, i64 #{rest_extent}, 1"
        emit_store(ScalarValueType::ByteRemainder, rest, "%local#{slot}")
      end
      emit_load_u16_be(data)
    end

    private def emit_load_u16_be(first_pointer : String) : String
      second_pointer = temp
      @lines << "  #{second_pointer} = getelementptr i8, ptr #{first_pointer}, i64 1"
      first_byte = temp
      second_byte = temp
      @lines << "  #{first_byte} = load i8, ptr #{first_pointer}, align 1"
      @lines << "  #{second_byte} = load i8, ptr #{second_pointer}, align 1"
      first_wide = temp
      second_wide = temp
      shifted_first = temp
      result = temp
      @lines << "  #{first_wide} = zext i8 #{first_byte} to i32"
      @lines << "  #{second_wide} = zext i8 #{second_byte} to i32"
      @lines << "  #{shifted_first} = shl i32 #{first_wide}, 8"
      @lines << "  #{result} = or i32 #{shifted_first}, #{second_wide}"
      result
    end
  end
end
