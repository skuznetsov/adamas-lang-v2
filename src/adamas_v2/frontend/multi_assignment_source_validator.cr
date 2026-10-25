module AdamasV2
  # Authenticates the flat target/value split and the punctuation which owns
  # each slot. MultiAssign children are never classified by Var-vs-expression
  # after the explicit target_count boundary.
  private class MultiAssignmentSourceValidator
    LAYOUT_FAILURE_PREFIX = "MultiAssign layout:"
    SOURCE_FAILURE_PREFIX = "multi-assignment source association:"

    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate! : Nil
      @nodes.each do |node|
        if node.multi_assignment_layout && !node.kind.multi_assign?
          reject_layout!("only MultiAssign may carry assignment layout metadata")
        end
        next unless node.kind.multi_assign?

        validate_node!(node)
      end
    end

    private def validate_node!(node : SyntaxNode) : Nil
      layout = node.multi_assignment_layout
      reject_layout!("MultiAssign requires layout metadata") unless layout
      layout = layout.not_nil!

      unless neutral_payload?(node) && layout.target_count >= 2
        reject_layout!("MultiAssign has invalid node payload or target count")
      end

      refs = node.children
      target_count = layout.target_count
      unless refs.size > target_count
        reject_layout!("MultiAssign requires at least one RHS child after its target prefix")
      end
      rhs_count = refs.size - target_count
      unless rhs_count == 1 || rhs_count == target_count
        reject_layout!("MultiAssign requires one RHS child or one RHS child per target")
      end

      children = refs.map do |ref|
        child = node_for_ref(ref)
        child || reject_layout!("MultiAssign child is outside the syntax arena")
      end
      targets = children[0...target_count]
      values = children[target_count..]
      valid_rhs = values.all? do |value|
        SyntaxNodeExpressionValidator.ordinary_expression_kind?(value.kind) || value.kind.assign?
      end
      reject_layout!("MultiAssign RHS children must be ordinary expressions or scalar Assign nodes") unless valid_rhs
      unless targets.all? { |target| valid_target_leaf?(target) }
        reject_layout!("MultiAssign target prefix must contain plain local Var or InstanceVariable nodes")
      end

      first_target = targets.first
      last_value = values.last
      unless first_target && last_value && node.span.start_byte == first_target.span.start_byte &&
             node.span.end_byte == last_value.span.end_byte
        reject_layout!("MultiAssign span must cover its complete target and RHS lists")
      end

      validate_source_association!(node, layout, targets, values)
    end

    private def validate_source_association!(
      node : SyntaxNode,
      layout : MultiAssignmentLayout,
      targets : Array(SyntaxNode),
      values : Array(SyntaxNode),
    ) : Nil
      assignment = layout.assignment_span
      assignment.validate_for!(@revision)
      unless @layout.span_matches?(assignment, "=")
        reject_source!("assignment span must identify exactly one authored '=' token")
      end

      targets.each do |target|
        if target.kind == SyntaxNodeKind::DiscardTarget
          unless target.name.nil? && @layout.span_matches?(target.span, "_")
            reject_source!("DiscardTarget must be a nameless source-owned underscore target")
          end
          next
        end

        name = target.name
        unless name
          reject_source!("target leaf must carry an exact source-owned name")
        end

        valid_source_name = if target.kind.var?
                              name != "_" && !name.ends_with?('?') && !name.ends_with?('!') &&
                                ContextualNameGrammar.local_binding_name?(name) &&
                                @layout.valid_identifier_spelling?(name, allow_suffix: false)
                            elsif target.kind.instance_variable?
                              @layout.valid_instance_variable_spelling?(name)
                            else
                              false
                            end
        unless valid_source_name && @layout.span_matches?(target.span, name)
          reject_source!("target Var or InstanceVariable spelling must match its complete source-owned name span")
        end
      end

      targets.each_cons_pair do |left, right|
        validate_comma_gap!(left.span.end_byte, right.span.start_byte, "target")
      end
      values.each_cons_pair do |left, right|
        validate_comma_gap!(left.span.end_byte, right.span.start_byte, "RHS")
      end

      last_target = targets.last
      first_value = values.first
      unless last_target && first_value
        reject_source!("MultiAssign target and RHS lists must both be nonempty")
      end
      equals = @layout.skip_horizontal_only(last_target.span.end_byte, first_value.span.start_byte)
      unless equals == assignment.start_byte &&
             @layout.skip_complete_syntax_trivia(assignment.end_byte, first_value.span.start_byte) == first_value.span.start_byte
        reject_source!("assignment token must separate the final target from the first RHS")
      end

      # Keep the node span check here too: it ties the operator and both child
      # groups to one source-authenticated statement.
      unless node.span.start_byte == targets.first.span.start_byte && node.span.end_byte == values.last.span.end_byte
        reject_source!("MultiAssign span does not match its ordered target and RHS children")
      end
    end

    private def validate_comma_gap!(left_end : Int64, right_start : Int64, role : String) : Nil
      comma = @layout.skip_horizontal_only(left_end, right_start)
      unless comma && comma < right_start && @revision.byte_at(comma) == ','.ord.to_u8 &&
             @layout.skip_complete_syntax_trivia(comma + 1, right_start) == right_start
        reject_source!("#{role} children must be separated by one source-owned comma")
      end
    end

    private def valid_target_leaf?(node : SyntaxNode) : Bool
      if node.kind == SyntaxNodeKind::DiscardTarget
        return node.name.nil? && node.children.empty? && node.value.nil? && node.call_form.nil? &&
          node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
          node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
          node.block_parameters.empty? && node.header_span.nil? && node.multi_assignment_layout.nil? &&
          @layout.span_matches?(node.span, "_")
      end

      name = node.name
      return false unless name && node.children.empty?
      return false unless node.kind.var? || node.kind.instance_variable?

      if node.kind.var?
        return false if name == "_" || name.ends_with?('?') || name.ends_with?('!')
        return false unless ContextualNameGrammar.local_binding_name?(name)
      end

      node.value.nil? && node.call_form.nil? &&
        node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? &&
        node.block_parameters.empty? && node.header_span.nil? && node.multi_assignment_layout.nil?
    end

    private def neutral_payload?(node : SyntaxNode) : Bool
      node.kind.multi_assign? && node.name.nil? && node.value.nil? && node.call_form.nil? &&
        node.name_span.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? &&
        node.block_parameters.empty? && node.header_span.nil?
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def reject_layout!(detail : String) : NoReturn
      raise ArgumentError.new("#{LAYOUT_FAILURE_PREFIX} #{detail}")
    end

    private def reject_source!(detail : String) : NoReturn
      raise ArgumentError.new("#{SOURCE_FAILURE_PREFIX} #{detail}")
    end
  end
end
