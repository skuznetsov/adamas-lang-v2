module AdamasV2
  # Authenticates the new method-formal nodes against their exact source
  # delimiters. Cross-node owner routes are checked separately below.
  private class MethodBlockParameterShapeValidator
    @revision : SourceRevision
    @layout : SyntaxSourceLayout

    def initialize(@revision : SourceRevision)
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(input : SyntaxNodeShapeInput) : Nil
      node = input.node
      unless input.revision.id == @revision.id
        raise ArgumentError.new("method block parameter shape input belongs to another source revision")
      end
      node.span.validate_for!(@revision)

      case node.kind
      when .method_block_parameter?
        validate_formal!(node, input.children)
      when .proc_type?
        validate_proc_type!(node, input.children)
      when .proc_type_inputs?
        validate_inputs!(node, input.children)
      else
        raise ArgumentError.new("method block parameter validator received another node kind")
      end
    end

    private def validate_formal!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      name = node.name
      name_span = node.name_span
      marker = node.header_span
      proc_type = children.first?
      unless clean_metadata?(node, keep_name: true, keep_name_span: true, keep_header: true) &&
             children.size == 1 && proc_type && proc_type.kind.proc_type? &&
             name && @layout.valid_identifier_spelling?(name, allow_suffix: false) && name_span &&
             @layout.span_matches?(name_span, name) && marker && marker.end_byte == marker.start_byte + 1 &&
             @layout.span_matches?(marker, "&") && marker.start_byte == node.span.start_byte &&
             name_span.start_byte == marker.end_byte && node.span.end_byte == proc_type.span.end_byte &&
             valid_colon_gap?(name_span.end_byte, proc_type.span.start_byte)
        raise ArgumentError.new("MethodBlockParameter requires an exact '&name : ProcType' source shape")
      end
    end

    private def validate_proc_type!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      inputs = children.first?
      output = children[1]?
      arrow = node.header_span
      unless clean_metadata?(node, keep_header: true) && children.size.in?(1, 2) && inputs && inputs.kind.proc_type_inputs? &&
             (output.nil? || relative_path?(output)) && arrow && @layout.span_matches?(arrow, "->") &&
             arrow.end_byte == arrow.start_byte + 2 && node.span.start_byte == inputs.span.start_byte &&
             inputs.span.end_byte <= arrow.start_byte && horizontal_only?(inputs.span.end_byte, arrow.start_byte) &&
             (!inputs.children.empty? || inputs.span.start_byte == arrow.start_byte && inputs.span.end_byte == arrow.start_byte) &&
             (output ? horizontal_only?(arrow.end_byte, output.span.start_byte) && node.span.end_byte == output.span.end_byte : node.span.end_byte == arrow.end_byte) &&
             !(inputs.children.empty? && output.nil?)
        raise ArgumentError.new("ProcType requires ordered Path inputs, an exact arrow, and a measured optional Path output")
      end
      if output.nil? && inputs.children.size != 1
        raise ArgumentError.new("omitted ProcType output requires exactly one input")
      end
    end

    private def validate_inputs!(node : SyntaxNode, children : Array(SyntaxNode)) : Nil
      unless clean_metadata?(node) && children.all? { |child| relative_path?(child) } &&
             (children.empty? ? node.span.start_byte == node.span.end_byte : node.span.start_byte == children.first.span.start_byte && node.span.end_byte == children.last.span.end_byte && valid_input_commas?(children))
        raise ArgumentError.new("ProcTypeInputs requires ordered relative single-segment Path children")
      end
    end

    private def valid_input_commas?(children : Array(SyntaxNode)) : Bool
      index = 1
      while index < children.size
        previous = children[index - 1]
        current = children[index]
        comma = skip_horizontal(previous.span.end_byte, current.span.start_byte)
        return false unless comma && comma < current.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8 &&
                            horizontal_only?(comma + 1, current.span.start_byte)
        index += 1
      end
      true
    end

    private def relative_path?(node : SyntaxNode) : Bool
      # Path nodes are independently source-validated before this pass. This
      # helper narrows that authenticated node to one relative segment without
      # resolving its child NodeRef a second time.
      node.kind.path? && !node.path_is_absolute && node.child_count == 1
    end

    private def valid_colon_gap?(start_byte : Int64, end_byte : Int64) : Bool
      colon = skip_horizontal(start_byte, end_byte)
      return false unless colon
      colon < end_byte && @revision.byte_at(colon) == ':'.ord.to_u8 && horizontal_only?(colon + 1, end_byte)
    end

    private def skip_horizontal(start_byte : Int64, end_byte : Int64) : Int64?
      return nil if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte && @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      cursor
    end

    private def horizontal_only?(start_byte : Int64, end_byte : Int64) : Bool
      return false if start_byte < 0 || start_byte > end_byte || end_byte > @revision.byte_size
      cursor = start_byte
      while cursor < end_byte
        return false unless @revision.byte_at(cursor).in?(0x20_u8, 0x09_u8)
        cursor += 1
      end
      true
    end

    private def clean_metadata?(node : SyntaxNode, keep_name : Bool = false, keep_name_span : Bool = false, keep_header : Bool = false) : Bool
      (keep_name || node.name.nil?) && (keep_name_span || node.name_span.nil?) && (keep_header || node.header_span.nil?) &&
        node.value.nil? && node.call_form.nil? && !node.path_is_absolute && !node.is_struct && !node.is_abstract &&
        node.visibility.nil? && node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty?
    end
  end

  # New helper nodes remain confined to a receiver-free nominal method
  # signature; local shape alone cannot grant a formal binding elsewhere.
  private class MethodBlockParameterOwnershipValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        parent_index_for_node = parent_index[index]?
        case node.kind
        when .method_block_parameter?
          unless parent_index_for_node && parent_index_for_node >= 0 && @nodes[parent_index_for_node].kind.method_signature? &&
                 @nodes[parent_index_for_node].children.includes?(node.ref)
            raise ArgumentError.new("MethodBlockParameter must be a direct MethodSignature child")
          end
          method_index = parent_index[parent_index_for_node]?
          unless method_index && method_index >= 0 && owner.valid?(method_index, parent_index, allow_visibility_wrapper: true)
            raise ArgumentError.new("MethodBlockParameter requires a receiver-free nominal MethodDef owner")
          end
        when .proc_type?
          unless parent_index_for_node && parent_index_for_node >= 0 && @nodes[parent_index_for_node].kind.method_block_parameter? &&
                 @nodes[parent_index_for_node].children.first? == node.ref
            raise ArgumentError.new("ProcType must be the sole child of MethodBlockParameter")
          end
        when .proc_type_inputs?
          unless parent_index_for_node && parent_index_for_node >= 0 && @nodes[parent_index_for_node].kind.proc_type? &&
                 @nodes[parent_index_for_node].children.first? == node.ref
            raise ArgumentError.new("ProcTypeInputs must be the first child of ProcType")
          end
        end
      end
    end
  end
end
