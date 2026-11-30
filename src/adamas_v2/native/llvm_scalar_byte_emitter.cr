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
      view = emit_borrowed_view(node.children.first)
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

    private def emit_borrowed_view(ref : NodeRef) : String
      unless @tree.value_type(ref).borrowed_bytes?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "borrowed byte intrinsic requires a BorrowedBytes value")
      end
      emit_value(ref).not_nil!
    end

    private def emit_borrowed_read_u16_be(node : ScalarNode) : String
      view_ref, offset_ref, fallback_ref = node.children
      unless @tree.value_type(offset_ref).byte_offset? && @tree.value_type(fallback_ref).u_int32?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "BorrowedReadU16BE requires ByteOffset and UInt32 operands")
      end

      view = emit_borrowed_view(view_ref)
      offset = emit_value(offset_ref).not_nil!
      fallback = emit_value(fallback_ref).not_nil!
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
      @lines << "  #{invalid_or_null} = or i1 #{is_null}, #{invalid}"

      label_id = @next_label
      @next_label += 1
      remaining_label = "bytes.remaining.#{label_id}"
      read_label = "bytes.read.#{label_id}"
      fallback_label = "bytes.fallback.#{label_id}"
      merge_label = "bytes.merge.#{label_id}"
      @lines << "  br i1 #{invalid_or_null}, label %#{fallback_label}, label %#{remaining_label}"

      emit_label(remaining_label)
      remaining = temp
      enough_bytes = temp
      @lines << "  #{remaining} = sub i64 #{extent}, #{offset}"
      @lines << "  #{enough_bytes} = icmp uge i64 #{remaining}, 2"
      @lines << "  br i1 #{enough_bytes}, label %#{read_label}, label %#{fallback_label}"

      emit_label(read_label)
      first_pointer = temp
      second_pointer = temp
      @lines << "  #{first_pointer} = getelementptr i8, ptr #{data}, i64 #{offset}"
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
      @lines << "  br label %#{merge_label}"

      emit_label(fallback_label)
      @lines << "  br label %#{merge_label}"
      emit_label(merge_label)
      value = temp
      @lines << "  #{value} = phi i32 [ #{fallback}, %#{fallback_label} ], [ #{result}, %#{read_label} ]"
      value
    end
  end
end
