require "set"

module AdamasV2
  # Authenticates the exact direct MethodBody slot for a brace CallWithBlock.
  # Parser grants control construction; this validator independently proves
  # the immutable owner, source spans, and receiver-free nominal method.
  private class MethodBodyBraceCallBlockOwnerValidator
    OWNER_REFUSAL = "MethodBody brace CallWithBlock requires a direct nominal method-body statement"

    @revision : SourceRevision
    @nodes : Array(SyntaxNode)
    @root : NodeRef
    @layout : SyntaxSourceLayout
    @block_parameter_validator : BlockParameterMetadataValidator
    @validated_route_mask : Array(Bool)?
    @parameter_names_by_method : Hash(Int32, Set(String))?

    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode), @root : NodeRef)
      @layout = SyntaxSourceLayout.new(@revision)
      @block_parameter_validator = BlockParameterMetadataValidator.new(@revision)
      @validated_route_mask = nil.as(Array(Bool)?)
      @parameter_names_by_method = nil.as(Hash(Int32, Set(String))?)
    end

    def first_unadmitted : SyntaxNode?
      parents, slots = build_parent_routes
      validate_routes(parents, slots)
    end

    def admitted_route_mask : Array(Bool)
      @validated_route_mask || Array(Bool).new(@nodes.size, false)
    end

    def parameter_names_by_method : Hash(Int32, Set(String))
      result = Hash(Int32, Set(String)).new
      (@parameter_names_by_method || {} of Int32 => Set(String)).each do |method_index, names|
        result[method_index] = names.dup
      end
      result
    end

    def validate_ownership!(parent_index : Array(Int32)) : Array(Bool)
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("#{OWNER_REFUSAL}: incomplete parent routes")
      end
      parents, slots = build_parent_routes
      unless parent_index == parents
        raise ArgumentError.new("#{OWNER_REFUSAL}: parent routes differ from the syntax arena")
      end
      if offender = validate_routes(parents, slots)
        raise ArgumentError.new(OWNER_REFUSAL)
      end
      admitted_route_mask
    end

    private def validate_routes(parents : Array(Int32), slots : Array(Int32)) : SyntaxNode?
      route_mask = Array(Bool).new(@nodes.size, false)
      parameter_names = Hash(Int32, Set(String)).new

      @nodes.each_with_index do |wrapper, index|
        next unless method_body_brace_candidate?(index.to_i32, wrapper, parents, slots)
        owner = direct_method_body_owner(index.to_i32, parents, slots)
        unless owner
          @validated_route_mask = nil
          @parameter_names_by_method = nil
          return wrapper
        end
        method_index = owner[1]
        unless valid_method_owner?(method_index, parents) && valid_call_with_block?(wrapper)
          @validated_route_mask = nil
          @parameter_names_by_method = nil
          return wrapper
        end

        block = node_for(wrapper.children.last)
        names = parameter_names[method_index]? || Set(String).new
        block.block_parameters.each { |parameter| names << parameter.name }
        parameter_names[method_index] = names
        route_mask[index] = true
      end

      @validated_route_mask = route_mask
      @parameter_names_by_method = parameter_names
      nil
    end

    private def method_body_brace_candidate?(
      index : Int32,
      wrapper : SyntaxNode,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Bool
      return false unless wrapper.kind.call_with_block? && wrapper.children.size == 2
      block = node_for(wrapper.children.last)
      brace_block?(block) && !direct_method_body_owner(index, parents, slots).nil?
    end

    # Returns the exact MethodBody and MethodDef indices for either a sole
    # statement child or a child of the body's sole Expressions aggregate.
    private def direct_method_body_owner(
      wrapper_index : Int32,
      parents : Array(Int32),
      slots : Array(Int32),
    ) : Tuple(Int32, Int32)?
      wrapper = @nodes[wrapper_index]?
      return nil unless wrapper && wrapper.kind.call_with_block?
      parent_index = parents[wrapper_index]?
      slot = slots[wrapper_index]?
      return nil unless parent_index && parent_index >= 0 && slot && slot >= 0
      parent = @nodes[parent_index]?
      return nil unless parent

      method_body_index = if parent.kind.method_body?
                            return nil unless parent.children.size == 1 && parent.children[slot]? == wrapper.ref
                            parent_index
                          elsif parent.kind.expressions?
                            body_index = parents[parent_index]?
                            return nil unless body_index && body_index >= 0
                            body = @nodes[body_index]?
                            return nil unless body && body.kind.method_body? && body.children.size == 1 &&
                                              body.children.first? == parent.ref && parent.children[slot]? == wrapper.ref
                            body_index
                          else
                            return nil
                          end

      method_index = parents[method_body_index]?
      return nil unless method_index && method_index >= 0
      {method_body_index, method_index}
    end

    private def valid_method_owner?(method_index : Int32, parents : Array(Int32)) : Bool
      owner_validator = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      owner_validator.valid?(method_index, parents, allow_visibility_wrapper: true) &&
        owner_validator.valid_source_prefix?(method_index, parents, allow_visibility_wrapper: true)
    end

    private def valid_call_with_block?(wrapper : SyntaxNode) : Bool
      return false unless wrapper.children.size == 2 && wrapper.name.nil? && wrapper.value.nil? &&
                          wrapper.integer_literal.nil? && wrapper.call_form.nil? && wrapper.name_span.nil? &&
                          !wrapper.path_is_absolute && !wrapper.is_struct && !wrapper.is_abstract &&
                          wrapper.visibility.nil? && wrapper.end_span.nil?

      call = node_for(wrapper.children[0])
      block = node_for(wrapper.children[1])
      form = call.call_form
      return false unless call.kind.call? && form &&
                          form.in?(CallForm::Receiver, CallForm::ReceiverParenthesized) &&
                          !call.children.empty? &&
                          call.children.skip(1).none? { |argument| node_for(argument).kind.named_argument? }
      return false unless block.kind.block? && brace_block?(block) && block.children.size == 1 &&
                          block.block_parameters.size == 1 && block.header_span && block.end_span
      return false unless @block_parameter_validator.valid_for?(block.span, block.block_parameters, block.header_span)

      ending = block.end_span.not_nil!
      body = node_for(block.children.first)
      wrapper.span.start_byte == call.span.start_byte && wrapper.span.end_byte == block.span.end_byte &&
        block.span.start_byte < ending.start_byte && block.span.end_byte == ending.end_byte &&
        ending.end_byte > ending.start_byte &&
        @revision.byte_at(ending.start_byte) == '}'.ord.to_u8 &&
        block.span.start_byte < @revision.byte_size && @revision.byte_at(block.span.start_byte) == '{'.ord.to_u8 &&
        @layout.skip_horizontal_only(call.span.end_byte, block.span.start_byte) == block.span.start_byte &&
        @layout.skip_horizontal_only(block.header_span.not_nil!.end_byte, body.span.start_byte) == body.span.start_byte &&
        @layout.skip_horizontal_only(body.span.end_byte, ending.start_byte) == ending.start_byte &&
        @layout.line_terminator_free?(block.span.start_byte, block.span.end_byte)
    end

    private def brace_block?(block : SyntaxNode) : Bool
      block.kind.block? && block.span.start_byte < @revision.byte_size &&
        block.span.end_byte > block.span.start_byte &&
        @revision.byte_at(block.span.start_byte) == '{'.ord.to_u8 &&
        @revision.byte_at(block.span.end_byte - 1) == '}'.ord.to_u8
    end

    private def build_parent_routes : Tuple(Array(Int32), Array(Int32))
      parents = Array(Int32).new(@nodes.size, -1)
      slots = Array(Int32).new(@nodes.size, -1)
      @nodes.each_with_index do |node, parent|
        node.children.each_with_index do |ref, slot|
          child = ref.index.to_i32
          next if child < 0 || child >= @nodes.size
          parents[child] = parent.to_i32
          slots[child] = slot.to_i32
        end
      end
      {parents, slots}
    end

    private def node_for(ref : NodeRef) : SyntaxNode
      @nodes[ref.index.to_i32]
    end
  end
end
