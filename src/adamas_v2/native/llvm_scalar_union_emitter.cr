module AdamasV2
  private class ScalarLLVMEmitter
    # The target data layout owns the geometry of these private typed slots.
    LOCAL_UNION_TYPE = "{ i1, i32 }"

    private def emit_union_wrap(node : ScalarNode) : String
      operand = node.children.first
      payload = emit_value(operand).not_nil!
      is_bool = @tree.value_type(operand).bool?
      if is_bool
        extended = temp
        @lines << "  #{extended} = zext i1 #{payload} to i32"
        payload = extended
      end
      type = llvm_type(ScalarValueType::Int32OrBool)
      tagged = temp
      value = temp
      @lines << "  #{tagged} = insertvalue #{type} poison, i1 #{is_bool}, 0"
      @lines << "  #{value} = insertvalue #{type} #{tagged}, i32 #{payload}, 1"
      value
    end

    private def emit_union_test(node : ScalarNode) : String
      value = emit_value(node.children.first).not_nil!
      known = @known_union_tests.try(&.[node.ref]?)
      return known.to_s unless known.nil?

      tag = temp
      result = temp
      @lines << "  #{tag} = extractvalue #{LOCAL_UNION_TYPE} #{value}, 0"
      @lines << "  #{result} = icmp eq i1 #{tag}, #{node.kind.union_test_type.not_nil!.bool?}"
      result
    end
  end
end
