require "./scalar_comparison_syntax"

module AdamasV2
  enum ScalarContractKind
    Requires
    Ensures
    Invariant
  end

  # Slot numbers refer to the enclosing function's scalar frame. The caller
  # supplies only bindings visible at the contract's evaluation point.
  record ScalarContractBinding, slot : Int32, type : ScalarValueType

  class ScalarContractError < Exception
    getter span : SourceSpan

    def initialize(@span : SourceSpan, message : String)
      super(message)
    end
  end

  # A closed, typed expression language. Calls and assignments cannot be
  # represented. Boolean operators retain their source order for short circuiting.
  class ScalarContractExpression
    getter type : ScalarValueType
    getter span : SourceSpan
    getter operation : String
    getter value : Int128?
    getter slot : Int32?

    @children : Array(ScalarContractExpression)
    @operators : Array(String)?

    def operators : Array(String)?
      @operators.try(&.dup)
    end

    private def initialize(
      @type : ScalarValueType,
      @span : SourceSpan,
      @operation : String,
      @value : Int128?,
      @slot : Int32?,
      children : Array(ScalarContractExpression),
      operators : Array(String)? = nil,
    )
      @children = children.dup
      @operators = operators.try(&.dup)
    end

    def children : Array(ScalarContractExpression)
      @children.dup
    end

    # The reference is the predicate expression, excluding the contract call.
    # The enclosing compiler authenticates the wrapper and supplies entry slots
    # for old(name), current slots for names, and the result type for ensures.
    def self.build(
      tree : SyntaxTree,
      ref : NodeRef,
      kind : ScalarContractKind,
      bindings : Hash(String, ScalarContractBinding),
      result : ScalarValueType?,
      budget : ScalarCompileBudget?,
    ) : ScalarContractExpression
      node = tree.resolve(ref)
      unless tree.language_profile.experimental_adamas?
        raise ScalarContractError.new(node.span, "contracts require the experimental Adamas profile")
      end

      expression = lower(tree, ref, kind, bindings, result, budget, 0)
      unless expression.type.bool?
        raise ScalarContractError.new(expression.span, "contract predicate must have type Bool")
      end
      if constant(expression) == 0
        raise ScalarContractError.new(expression.span, "contract predicate is always false")
      end
      expression
    end

    private def self.supported?(type : ScalarValueType) : Bool
      type.in?(ScalarValueType::Int32, ScalarValueType::UInt32, ScalarValueType::UInt64, ScalarValueType::Bool)
    end

    private def self.lower(
      tree : SyntaxTree,
      ref : NodeRef,
      kind : ScalarContractKind,
      bindings : Hash(String, ScalarContractBinding),
      result : ScalarValueType?,
      budget : ScalarCompileBudget?,
      depth : Int32,
      negate_literal : Bool = false,
    ) : ScalarContractExpression
      node = tree.resolve(ref)
      if depth >= ScalarCompileBudget::MAX_ACTIVE_LOWER_NODES
        raise ScalarBudgetExceeded.new(node.span, "contract expression depth exceeds the scalar lowering limit")
      end
      budget.try(&.enter_lower_node!(node.span))
      begin
        budget.try(&.consume!(node.span))
        if negate_literal
          unless node.kind.number_literal?
            raise ScalarContractError.new(node.span, "unary minus requires an Int32 literal in a contract")
          end
          return literal(node, true)
        end

        case node.kind
        when .number_literal?
          return literal(node, false)
        when .bool_literal?
          value = case node.value
                  when "true"  then 1_i128
                  when "false" then 0_i128
                  else              raise ScalarContractError.new(node.span, "invalid Bool literal")
                  end
          return new(ScalarValueType::Bool, node.span, "literal", value, nil, [] of ScalarContractExpression)
        when .var?, .instance_variable?
          return reference(node, kind, bindings, result)
        when .expressions_paren?
          children = node.children
          unless children.size == 1
            raise ScalarContractError.new(node.span, "contract parentheses require one expression")
          end
          child = lower(tree, children.first, kind, bindings, result, budget, depth + 1)
          # Keep the authored parentheses in the diagnostic span.
          return new(child.type, node.span, child.operation, child.value, child.slot, child.children, child.operators)
        when .not?
          children = node.children
          unless children.size == 1
            raise ScalarContractError.new(node.span, "Boolean negation requires one operand")
          end
          child = lower(tree, children.first, kind, bindings, result, budget, depth + 1)
          unless child.type.bool?
            raise ScalarContractError.new(child.span, "Boolean negation requires a Bool operand")
          end
          return new(ScalarValueType::Bool, node.span, "!", nil, nil, [child])
        when .and?, .or?
          children = node.children
          unless children.size == 2
            raise ScalarContractError.new(node.span, "logical operators require two operands")
          end
          left = lower(tree, children.first, kind, bindings, result, budget, depth + 1)
          right = lower(tree, children.last, kind, bindings, result, budget, depth + 1)
          unless left.type.bool? && right.type.bool?
            raise ScalarContractError.new(node.span, "logical operators require Bool operands")
          end
          return new(ScalarValueType::Bool, node.span, node.kind.and? ? "&&" : "||", nil, nil, [left, right])
        when .membership?
          left_ref, rhs_ref = node.children
          left = lower(tree, left_ref, kind, bindings, result, budget, depth + 1)
          raise ScalarContractError.new(left.span, "membership requires an Int32 left operand") unless left.type.int32?
          rhs = tree.resolve(rhs_ref)
          refs = MembershipSyntax.constants(rhs) { |item| tree.resolve(item) }
          unless refs && (node.value.nil? || node.value == MembershipSyntax::NEGATED)
            raise ScalarContractError.new(rhs.span, "contract membership requires literal Int32 bounds or entries")
          end
          entries = refs.map { |item| lower(tree, item, kind, bindings, result, budget, depth + 1) }
          operation = rhs.kind.expressions_paren? ? "range" : "list"
          member = new(ScalarValueType::Bool, node.span, operation, nil, nil, [left] + entries)
          return member unless node.value == MembershipSyntax::NEGATED
          return new(ScalarValueType::Bool, node.span, "!", nil, nil, [member])
        when .call?
          return reference(node, kind, bindings, result) if node.call_form.try(&.implicit?) && node.children.empty?

          name = node.name
          if name == "old" && node.call_form.try(&.parenthesized_direct?)
            unless kind.ensures?
              raise ScalarContractError.new(node.span, "old is available only in ensures")
            end
            if bindings.has_key?("old")
              raise ScalarContractError.new(node.span, "'old' is reserved for the entry value in ensures")
            end
            children = node.children
            unless children.size == 1
              raise ScalarContractError.new(node.span, "old requires one direct bound name or field")
            end
            operand = tree.resolve(children.first)
            unless operand.kind.var? || operand.kind.instance_variable? ||
                   (operand.kind.call? && operand.call_form.try(&.implicit?) && operand.children.empty?)
              raise ScalarContractError.new(operand.span, "old requires a direct bound name or field")
            end
            # Account for the operand even though it is not retained as a child.
            bound = lower(tree, children.first, kind, bindings, nil, budget, depth + 1)
            unless bound.operation == "local"
              raise ScalarContractError.new(operand.span, "old requires a direct bound name or field")
            end
            return new(bound.type, node.span, "old", nil, bound.slot, [] of ScalarContractExpression)
          end

          if name == "not" && node.call_form.in?(CallForm::ImplicitArguments, CallForm::ParenthesizedDirect)
            raise ScalarContractError.new(node.span, "not is a name here. For Boolean negation use ! before the predicate")
          end
          unless node.call_form.try(&.operator?) && name
            raise ScalarContractError.new(node.span, "contract predicates cannot call '#{name}'")
          end
          children = node.children
          if name == "-" && children.size == 1
            value = lower(tree, children.first, kind, bindings, result, budget, depth + 1, true)
            return new(value.type, node.span, "literal", value.value, nil, [] of ScalarContractExpression)
          end
          if ScalarComparisonSyntax.comparison?(node)
            spine = ScalarComparisonSyntax.spine(tree, node) || raise ScalarContractError.new(node.span, "invalid comparison")
            refs, operators = spine
            budget.try(&.consume!(node.span, operators.size - 1)) if operators.size > 1
            operands = refs.map { |item| lower(tree, item, kind, bindings, result, budget, depth + 1) }
            operators.each_with_index do |op, i|
              lhs = operands[i]
              rhs = operands[i + 1]
              unless lhs.type == rhs.type
                raise ScalarContractError.new(rhs.span, "contract operands of #{op} must have the same type")
              end
              if lhs.type.bool? && !op.in?("==", "!=")
                raise ScalarContractError.new(rhs.span, "ordered comparisons require integer operands")
              end
            end
            return new(ScalarValueType::Bool, node.span, "compare", nil, nil, operands, operators)
          end
          unless children.size == 2 && name.in?("+", "-", "*")
            raise ScalarContractError.new(node.span, "operator is outside the pure contract expression slice")
          end
          left = lower(tree, children.first, kind, bindings, result, budget, depth + 1)
          right = lower(tree, children.last, kind, bindings, result, budget, depth + 1)
          unless left.type.int32? && right.type.int32?
            raise ScalarContractError.new(node.span, "contract arithmetic requires Int32 operands")
          end
          return new(ScalarValueType::Int32, node.span, name, nil, nil, [left, right])
        else
          raise ScalarContractError.new(node.span, "expression is outside the pure contract expression slice")
        end
      ensure
        budget.try(&.leave_lower_node!)
      end
    end

    private def self.reference(
      node : SyntaxNode,
      kind : ScalarContractKind,
      bindings : Hash(String, ScalarContractBinding),
      result : ScalarValueType?,
    ) : ScalarContractExpression
      name = node.name || raise ScalarContractError.new(node.span, "contract name has no spelling")
      name = "@#{name.lchop("@")}" if node.kind.instance_variable?
      if name == "result" && kind.ensures?
        unless result && supported?(result)
          raise ScalarContractError.new(node.span, "result requires an ensures clause with a supported result type")
        end
        return new(result, node.span, "result", nil, nil, [] of ScalarContractExpression)
      end
      binding = bindings[name]? || raise ScalarContractError.new(node.span, "unbound contract name '#{name}'")
      unless binding.slot >= 0 && supported?(binding.type)
        raise ScalarContractError.new(node.span, "contract name '#{name}' has an unsupported scalar binding")
      end
      new(binding.type, node.span, "local", nil, binding.slot, [] of ScalarContractExpression)
    end

    private def self.literal(node : SyntaxNode, negate : Bool) : ScalarContractExpression
      payload = node.integer_literal
      unless payload && !node.float_literal
        raise ScalarContractError.new(node.span, "contract literal must be an integer")
      end
      type = ScalarValueType::Int32
      value = case payload.kind
              when .decimal_u_int64?, .hex_u_int64?
                type = ScalarValueType::UInt64
                payload.value.to_i128
              when .decimal_u_int32?, .hex_u_int32?
                type = ScalarValueType::UInt32
                payload.value.to_i128
              else
                unless payload.kind.in?(IntegerLiteralKind::Decimal, IntegerLiteralKind::DecimalInt32, IntegerLiteralKind::HexInt32) &&
                       !payload.raw_spelling.ends_with?("_i64") && payload.value.is_a?(Int64)
                  raise ScalarContractError.new(node.span, "contract literal must be Int32, UInt32, or UInt64")
                end
                payload.value.to_i128
              end
      if negate
        unless type.int32?
          raise ScalarContractError.new(node.span, "unary minus requires an Int32 literal in a contract")
        end
        value = -value
      end
      if type.int32? && !value.in?(Int32::MIN.to_i128..Int32::MAX.to_i128)
        raise ScalarContractError.new(node.span, "contract Int32 literal is out of range")
      end
      if type.u_int32? && !value.in?(0_i128..UInt32::MAX.to_i128)
        raise ScalarContractError.new(node.span, "contract UInt32 literal is out of range")
      end
      if type.u_int64? && !value.in?(0_i128..UInt64::MAX.to_i128)
        raise ScalarContractError.new(node.span, "contract UInt64 literal is out of range")
      end
      new(type, node.span, "literal", value, nil, [] of ScalarContractExpression)
    end

    # Evaluate only when the actually executed path is known and cannot
    # overflow. Unknown values and checked-arithmetic traps remain runtime checks.
    private def self.constant(expression : ScalarContractExpression) : Int128?
      op = expression.operation
      return expression.value if op == "literal"
      return nil if op.in?("local", "old", "result")
      children = expression.children
      left = constant(children.first)
      return nil if left.nil?
      return left == 0 ? 1_i128 : 0_i128 if op == "!"
      return 0_i128 if op == "&&" && left == 0
      return 1_i128 if op == "||" && left != 0
      case op
      when "compare"
        expression.operators.not_nil!.each_with_index do |operator, i|
          next_value = constant(children[i + 1])
          return nil if next_value.nil?
          matched = case operator
                    when "==" then left == next_value
                    when "!=" then left != next_value
                    when "<"  then left < next_value
                    when "<=" then left <= next_value
                    when ">"  then left > next_value
                    when ">=" then left >= next_value
                    else           raise ArgumentError.new("unknown contract comparison")
                    end
          return 0_i128 unless matched
          left = next_value
        end
        return 1_i128
      when "range"
        return children[1].value.not_nil! <= left && left < children[2].value.not_nil! ? 1_i128 : 0_i128
      when "list"
        return children.skip(1).any? { |item| item.value == left } ? 1_i128 : 0_i128
      end
      right = constant(children.last)
      return nil if right.nil?
      case op
      when "&&", "||" then right
      when "+", "-", "*"
        value = case op
                when "+" then left + right
                when "-" then left - right
                else          left * right
                end
        value if value.in?(Int32::MIN.to_i128..Int32::MAX.to_i128)
      else
        nil
      end
    end
  end
end
