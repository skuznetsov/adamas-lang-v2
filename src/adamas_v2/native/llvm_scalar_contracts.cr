module AdamasV2
  module ScalarContractEmission
    private def emit_contract_checks(checks : Array(ScalarContractExpression), result : String? = nil) : Nil
      checks.each do |check|
        condition = emit_contract_expression(check, result)
        emit_contract_guard(condition)
      end
    end

    private def emit_contract_expression(expression : ScalarContractExpression, result : String?) : String
      type = expression.type
      case expression.operation
      when "literal"
        value = expression.value || raise ArgumentError.new("contract literal has no value")
        type.bool? ? (value == 0 ? "false" : "true") : value.to_s
      when "local"
        slot = expression.slot || raise ArgumentError.new("contract local has no slot")
        value = temp
        @lines << "  #{value} = load #{llvm_type(type)}, ptr %local#{slot}, align #{llvm_alignment(type)}"
        value
      when "old"
        slot = expression.slot || raise ArgumentError.new("contract old value has no slot")
        "%arg#{slot}"
      when "result"
        result || raise ArgumentError.new("contract result is unavailable")
      when "&&", "||"
        emit_contract_logical(expression, result)
      when "!"
        value = emit_contract_expression(expression.children[0], result)
        negated = temp
        @lines << "  #{negated} = xor i1 #{value}, true"
        negated
      when "compare"
        emit_contract_comparison(expression, result)
      when "range", "list"
        operands = expression.children
        value = emit_contract_expression(operands.shift, result)
        constants = operands.map { |item| item.value.not_nil!.to_s }
        emit_membership_values(value, constants, expression.operation == "range", false)
      when "+", "-", "*"
        left, right = expression.children
        left_value = emit_contract_expression(left, result)
        right_value = emit_contract_expression(right, result)
        intrinsic = case expression.operation
                    when "+" then "sadd"
                    when "-" then "ssub"
                    else          "smul"
                    end
        emit_contract_arithmetic(intrinsic, left_value, right_value)
      else
        raise ArgumentError.new("unsupported contract operation #{expression.operation}")
      end
    end

    private def emit_contract_comparison(expression : ScalarContractExpression, result : String?) : String
      operands = expression.children
      operators = expression.operators.not_nil!
      type = operands.first.type
      left = emit_contract_expression(operands.first, result)
      if operators.size == 1
        right = emit_contract_expression(operands.last, result)
        return emit_comparison_values(operators.first, type, left, right)
      end

      # Predicates have no writes or user dispatch. Carry each middle
      # value in SSA and evaluate later operands only on a successful edge.
      id = @next_label
      @next_label += 1
      failed = "contract.chain.false.#{id}"
      passed = "contract.chain.true.#{id}"
      merge = "contract.chain.merge.#{id}"
      operators.each_with_index do |operator, i|
        right = emit_contract_expression(operands[i + 1], result)
        comparison = emit_comparison_values(operator, type, left, right)
        continuation = i + 1 == operators.size ? passed : "contract.chain.next.#{id}.#{i}"
        @lines << "  br i1 #{comparison}, label %#{continuation}, label %#{failed}"
        emit_label(continuation)
        left = right
      end
      @lines << "  br label %#{merge}"
      emit_label(failed)
      @lines << "  br label %#{merge}"
      emit_label(merge)
      value = temp
      @lines << "  #{value} = phi i1 [ true, %#{passed} ], [ false, %#{failed} ]"
      value
    end

    private def emit_contract_logical(expression : ScalarContractExpression, result : String?) : String
      left, right = expression.children
      left_value = emit_contract_expression(left, result)
      label_id = @next_label
      @next_label += 1
      right_label = "contract.right.#{label_id}"
      right_done_label = "contract.right.done.#{label_id}"
      short_label = "contract.short.#{label_id}"
      merge_label = "contract.merge.#{label_id}"
      if expression.operation == "&&"
        @lines << "  br i1 #{left_value}, label %#{right_label}, label %#{short_label}"
        short_value = "false"
      else
        @lines << "  br i1 #{left_value}, label %#{short_label}, label %#{right_label}"
        short_value = "true"
      end
      emit_label(short_label)
      @lines << "  br label %#{merge_label}"
      emit_label(right_label)
      right_value = emit_contract_expression(right, result)
      @lines << "  br label %#{right_done_label}"
      # A nested right operand can introduce control flow. Use a stable phi predecessor.
      emit_label(right_done_label)
      @lines << "  br label %#{merge_label}"
      emit_label(merge_label)
      value = temp
      @lines << "  #{value} = phi i1 [ #{short_value}, %#{short_label} ], [ #{right_value}, %#{right_done_label} ]"
      value
    end

    private def emit_contract_arithmetic(intrinsic : String, left : String, right : String) : String
      pair = temp
      value = temp
      overflow = temp
      @lines << "  #{pair} = call { i32, i1 } @llvm.#{intrinsic}.with.overflow.i32(i32 #{left}, i32 #{right})"
      @lines << "  #{value} = extractvalue { i32, i1 } #{pair}, 0"
      @lines << "  #{overflow} = extractvalue { i32, i1 } #{pair}, 1"
      emit_contract_guard(overflow, trap_when_true: true)
      value
    end

    private def emit_contract_guard(condition : String, trap_when_true : Bool = false) : Nil
      label_id = @next_label
      @next_label += 1
      failure_label = "contract.failure.#{label_id}"
      continue_label = "contract.continue.#{label_id}"
      true_label, false_label = trap_when_true ? {failure_label, continue_label} : {continue_label, failure_label}
      @lines << "  br i1 #{condition}, label %#{true_label}, label %#{false_label}"
      emit_label(failure_label)
      @lines << "  call void @llvm.trap()"
      @lines << "  unreachable"
      emit_label(continue_label)
    end
  end
end
