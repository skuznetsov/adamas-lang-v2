module AdamasV2
  private class ScalarLLVMEmitter
    private def emit_hosted_frame_export_wrapper(entry : ScalarEmissionEntry, public_name : String) : Nil
      parameters = entry.parameter_types
      unless parameters == [ScalarValueType::BorrowedBytes, ScalarValueType::FrameOutput] &&
             entry.result_type.frame_status?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "hosted frame export signature is outside the validated ABI")
      end

      @lines << "define i32 @#{public_name}(ptr %arg0_data, i64 %arg0_extent, ptr %arg1_output) {"
      @lines << "entry:"
      input_is_null = temp
      output_is_null = temp
      invalid_argument = temp
      @lines << "  #{input_is_null} = icmp eq ptr %arg0_data, null"
      @lines << "  #{output_is_null} = icmp eq ptr %arg1_output, null"
      @lines << "  #{invalid_argument} = or i1 #{input_is_null}, #{output_is_null}"
      @lines << "  br i1 #{invalid_argument}, label %export.invalid, label %export.invoke"

      @lines << "export.invalid:"
      @lines << "  ret i32 #{HostedFrameStatus::InvalidArgument.value}"

      @lines << "export.invoke:"
      borrowed_first = temp
      borrowed_pair = temp
      @lines << "  #{borrowed_first} = insertvalue { ptr, i64 } poison, ptr %arg0_data, 0"
      @lines << "  #{borrowed_pair} = insertvalue { ptr, i64 } #{borrowed_first}, i64 %arg0_extent, 1"
      stage = temp
      ready_pointer = temp
      result = temp
      @lines << "  #{stage} = alloca %adamas.frame.stage, align 4"
      @lines << "  #{ready_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{stage}, i32 0, i32 2"
      @lines << "  store i1 false, ptr #{ready_pointer}, align 1"
      @lines << "  #{result} = alloca i32, align 4"

      overflow = temp
      @lines << "  #{overflow} = call i1 @#{transport_symbol(entry)}({ ptr, i64 } #{borrowed_pair}, ptr #{stage}, ptr #{result})"
      @lines << "  br i1 #{overflow}, label %export.overflow, label %export.status"

      @lines << "export.overflow:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"

      authored_status = temp
      is_ok = temp
      @lines << "export.status:"
      @lines << "  #{authored_status} = load i32, ptr #{result}, align 4"
      @lines << "  #{is_ok} = icmp eq i32 #{authored_status}, #{HostedFrameStatus::Ok.value}"
      @lines << "  br i1 #{is_ok}, label %export.ok, label %export.return_status"

      @lines << "export.return_status:"
      @lines << "  ret i32 #{authored_status}"

      @lines << "export.ok:"
      ready = temp
      @lines << "  #{ready} = load i1, ptr #{ready_pointer}, align 1"
      @lines << "  br i1 #{ready}, label %export.copy, label %export.missing_stage"

      @lines << "export.missing_stage:"
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"

      kind_pointer = temp
      payload_pointer = temp
      kind = temp
      payload_size = temp
      caller_payload_pointer = temp
      @lines << "export.copy:"
      @lines << "  #{kind_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{stage}, i32 0, i32 0"
      @lines << "  #{payload_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{stage}, i32 0, i32 1"
      @lines << "  #{kind} = load i32, ptr #{kind_pointer}, align 4"
      @lines << "  #{payload_size} = load i32, ptr #{payload_pointer}, align 4"
      @lines << "  #{caller_payload_pointer} = getelementptr i8, ptr %arg1_output, i64 4"
      @lines << "  store i32 #{kind}, ptr %arg1_output, align 4"
      @lines << "  store i32 #{payload_size}, ptr #{caller_payload_pointer}, align 4"
      @lines << "  ret i32 #{HostedFrameStatus::Ok.value}"
      @lines << "}"
    end

    private def emit_uint32_to_uint64(node : ScalarNode) : String
      child = node.children.first
      unless @tree.value_type(child).u_int32? && @tree.value_type(node.ref).u_int64?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "UInt32ToUInt64 requires a UInt32 child and UInt64 result")
      end
      value = emit_value(child).not_nil!
      result = temp
      @lines << "  #{result} = zext i32 #{value} to i64"
      result
    end

    private def emit_frame_status_literal(node : ScalarNode) : String
      unless @tree.value_type(node.ref).frame_status?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FrameStatusLiteral requires a FrameStatus result")
      end
      node.value.not_nil!.to_s
    end

    private def emit_frame_stage_output(node : ScalarNode) : Nil
      output_ref, kind_ref, payload_size_ref = node.children
      unless @tree.value_type(output_ref).frame_output? &&
             @tree.value_type(kind_ref).u_int32? &&
             @tree.value_type(payload_size_ref).u_int32? &&
             @tree.value_type(node.ref).no_value?
        raise NativeBackendAbort.new(NativeDiagnosticCode::InvalidScalarTree, "FrameStageOutput requires FrameOutput and two UInt32 fields")
      end

      # Evaluate each authored argument before replacing the staged fields.
      output = emit_value(output_ref).not_nil!
      kind = emit_value(kind_ref).not_nil!
      payload_size = emit_value(payload_size_ref).not_nil!

      kind_pointer = temp
      payload_pointer = temp
      ready_pointer = temp
      @lines << "  #{kind_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{output}, i32 0, i32 0"
      @lines << "  #{payload_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{output}, i32 0, i32 1"
      @lines << "  #{ready_pointer} = getelementptr inbounds %adamas.frame.stage, ptr #{output}, i32 0, i32 2"
      @lines << "  store i32 #{kind}, ptr #{kind_pointer}, align 4"
      @lines << "  store i32 #{payload_size}, ptr #{payload_pointer}, align 4"
      @lines << "  store i1 true, ptr #{ready_pointer}, align 1"
    end
  end
end
