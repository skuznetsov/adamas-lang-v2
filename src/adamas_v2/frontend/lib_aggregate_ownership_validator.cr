require "set"

module AdamasV2
  # Authenticates Lib struct/union members against their source-owned final
  # LibBody. Field RHS types and struct Include targets are returned only after
  # their direct source roles have been checked.
  private class LibAggregateOwnershipValidator
    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @layout : SyntaxSourceLayout,
    )
    end

    # Returns `{aggregate_type_refs, struct_include_refs}`. The first set is
    # limited to recursive type-role nodes below authenticated field RHSs and
    # Include targets; the second contains direct Includes under struct bodies.
    def validate_ownership!(parent_index : Array(Int32)) : Tuple(Set(NodeRef), Set(NodeRef))
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("lib aggregate parent index must cover the complete syntax arena")
      end

      authorized_type_refs = Set(NodeRef).new
      authenticated_include_refs = Set(NodeRef).new

      @nodes.each_with_index do |node, index|
        case node.kind
        when .lib_aggregate_def?
          validate_aggregate_definition!(node, index.to_i32, parent_index)
        when .lib_aggregate_body?
          validate_aggregate_body!(node, index.to_i32, parent_index, authorized_type_refs, authenticated_include_refs)
        when .lib_aggregate_field?
          validate_aggregate_field!(node, index.to_i32, parent_index, authorized_type_refs)
        end
      end

      {authorized_type_refs, authenticated_include_refs}
    end

    private def validate_aggregate_definition!(node : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      children = resolve_children(node)
      name = children[0]?
      body = children[1]?
      ending = node.end_span
      keyword = node.is_struct ? "struct" : "union"
      unless clean_metadata?(node, keep_end: true, allow_struct: true) &&
             node.is_struct == source_struct_discriminator?(node) && children.size == 2 &&
             name && name.kind.path? && !name.path_is_absolute && name.children.size == 1 &&
             @layout.valid_constant_path_layout?(name, resolve_children(name)) &&
             body && body.kind.lib_aggregate_body? && ending &&
             source_word_at?(node.span.start_byte, keyword) &&
             @layout.keyword_span_matches?(ending, "end") && source_word_at?(ending.start_byte, "end") &&
             node.span.start_byte < name.span.start_byte && node.span.end_byte == ending.end_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + keyword.bytesize, name.span.start_byte) == name.span.start_byte &&
             ending.start_byte >= body.span.end_byte &&
             valid_aggregate_lib_route?(index, parent_index)
        raise ArgumentError.new("LibAggregateDef requires a source-matching struct/union header, Path, body, and exact end")
      end
    end

    private def validate_aggregate_body!(
      node : SyntaxNode,
      index : Int32,
      parent_index : Array(Int32),
      authorized_type_refs : Set(NodeRef),
      authenticated_include_refs : Set(NodeRef),
    ) : Nil
      parent = parent_node(index, parent_index)
      aggregate = parent
      ending = aggregate.try(&.end_span)
      name = aggregate.try { |value| resolve_children(value).first? }
      members = resolve_children(node)

      unless clean_metadata?(node) && aggregate && aggregate.kind.lib_aggregate_def? &&
             aggregate.children[1]? == node.ref && name && ending &&
             valid_aggregate_lib_route?(aggregate.ref.index.to_i32, parent_index) &&
             valid_aggregate_body_layout?(node, members, name, ending)
        raise ArgumentError.new("LibAggregateBody must be the ordered direct body of one source-owned LibAggregateDef")
      end

      members.each do |member|
        case member.kind
        when .lib_aggregate_field?
          # The field validator authenticates its source layout and recursive
          # type subtree independently, so forged fields cannot inherit this
          # membership fact from the body whitelist alone.
          next
        when .include?
          unless aggregate.is_struct && valid_include_member?(member)
            raise ArgumentError.new("LibAggregateBody Include requires a direct struct owner and exact source target")
          end
          target = resolve_children(member).first
          collect_type_role_refs!(target, authorized_type_refs) if target.kind.path? || target.kind.generic_type?
          authenticated_include_refs << member.ref
        else
          unless macro_body_member?(member.kind)
            raise ArgumentError.new("LibAggregateBody contains a member outside fields, struct Include, and macro templates")
          end
        end
      end
    end

    private def validate_aggregate_field!(node : SyntaxNode, index : Int32, parent_index : Array(Int32), authorized_type_refs : Set(NodeRef)) : Nil
      children = resolve_children(node)
      parent = parent_node(index, parent_index)
      aggregate = parent.try { |body| parent_node(body.ref.index.to_i32, parent_index) }
      type = children.last?
      unless clean_metadata?(node) && parent && parent.kind.lib_aggregate_body? && parent.children.includes?(node.ref) &&
             aggregate && aggregate.kind.lib_aggregate_def? && valid_aggregate_lib_route?(aggregate.ref.index.to_i32, parent_index) &&
             children.size >= 2 && type && (type.kind.common_type_root? || type.kind.proc_type?) &&
             valid_aggregate_field_names?(children[0...-1], aggregate) &&
             valid_aggregate_field_layout?(node, children, type)
        raise ArgumentError.new("LibAggregateField must own ordered Var names, one shared type RHS, and a direct aggregate body")
      end

      collect_type_role_refs!(type.not_nil!, authorized_type_refs)
    end

    private def valid_aggregate_body_layout?(
      body : SyntaxNode,
      members : Array(SyntaxNode),
      name : SyntaxNode,
      ending : SourceSpan,
    ) : Bool
      first_start = members.first?.try(&.span.start_byte) || ending.start_byte
      return false unless first_start > name.span.end_byte &&
                          @layout.skip_complete_control_separators(name.span.end_byte, first_start) == first_start
      return false unless body.span.start_byte <= body.span.end_byte && body.span.end_byte <= ending.start_byte

      if members.empty?
        return body.span.start_byte == ending.start_byte && body.span.end_byte == ending.start_byte &&
          @layout.skip_complete_control_separators(ending.start_byte, ending.start_byte) == ending.start_byte
      end

      return false unless body.span.start_byte == members.first.span.start_byte && body.span.end_byte == members.last.span.end_byte
      members.each_cons_pair do |previous, current|
        return false unless @layout.skip_complete_control_separators(previous.span.end_byte, current.span.start_byte) == current.span.start_byte
      end
      @layout.skip_complete_control_separators(members.last.span.end_byte, ending.start_byte) == ending.start_byte
    end

    private def valid_aggregate_field_layout?(node : SyntaxNode, children : Array(SyntaxNode), type : SyntaxNode) : Bool
      names = children[0...-1]
      return false if names.empty? || node.span.start_byte != names.first.span.start_byte || node.span.end_byte != type.span.end_byte

      cursor = names.first.span.end_byte
      names.skip(1).each do |name|
        comma = @layout.skip_complete_syntax_trivia(cursor, name.span.start_byte)
        return false unless comma && comma < name.span.start_byte && @revision.byte_at(comma) == ','.ord.to_u8
        return false unless @layout.skip_complete_syntax_trivia(comma + 1, name.span.start_byte) == name.span.start_byte
        cursor = name.span.end_byte
      end

      colon = @layout.skip_complete_syntax_trivia(cursor, type.span.start_byte)
      return false unless colon && colon < type.span.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      @layout.skip_complete_syntax_trivia(colon + 1, type.span.start_byte) == type.span.start_byte
    end

    private def valid_aggregate_field_name?(node : SyntaxNode) : Bool
      name = node.name
      return false unless name

      node.kind.var? && node.children.empty? && clean_metadata?(node, keep_name: true) &&
        @layout.valid_identifier_spelling?(name, allow_suffix: false) &&
        source_field_name_token_at?(node.span.start_byte, node.span.end_byte, name)
    end

    private def valid_aggregate_field_names?(names : Array(SyntaxNode), aggregate : SyntaxNode) : Bool
      return false if names.empty? || !names.all? { |name| valid_aggregate_field_name?(name) }

      first_name = names.first.name
      first_name != "end" && !(aggregate.is_struct && first_name == "include")
    end

    private def valid_include_member?(node : SyntaxNode) : Bool
      children = resolve_children(node)
      target = children.first?
      unless node.kind.include? && clean_metadata?(node) && children.size == 1 && target &&
             (target.kind.path? || target.kind.generic_type? ||
             (target.kind.var? && target.name == "self" && target.children.empty? && @layout.span_matches?(target.span, "self"))) &&
             source_word_at?(node.span.start_byte, "include") && node.span.end_byte == target.span.end_byte &&
             @layout.skip_complete_syntax_trivia(node.span.start_byte + "include".bytesize, target.span.start_byte) == target.span.start_byte
        return false
      end

      if target.kind.path?
        @layout.valid_constant_path_layout?(target, resolve_children(target))
      else
        true
      end
    end

    private def valid_aggregate_lib_route?(aggregate_index : Int32, parent_index : Array(Int32)) : Bool
      aggregate = @nodes[aggregate_index]?
      return false unless aggregate && aggregate.kind.lib_aggregate_def?

      body_index = parent_index[aggregate_index]?
      return false unless body_index && body_index >= 0
      lib_body = @nodes[body_index]?
      return false unless lib_body && lib_body.kind.lib_body? && lib_body.children.includes?(aggregate.ref)

      lib_index = parent_index[body_index]?
      return false unless lib_index && lib_index >= 0
      lib_node = @nodes[lib_index]?
      return false unless lib_node && lib_node.kind.lib_def?

      # LibSourceOwnershipValidator runs first and authenticates LibDef/LibBody
      # source layout. Keep this as a parent-corridor check instead of rescanning
      # all Lib members for each aggregate field.
      lib_children = resolve_children(lib_node)
      lib_children.size == 2 && lib_children[1].kind.lib_body? &&
        lib_children[1].ref == lib_body.ref &&
        parent_index[aggregate_index] == body_index &&
        parent_index[body_index] == lib_index &&
        lib_body.children.includes?(aggregate.ref)
    end

    private def collect_type_role_refs!(node : SyntaxNode, refs : Set(NodeRef)) : Nil
      refs << node.ref
      children = resolve_children(node)
      case node.kind
      when .path?
        unless @layout.valid_constant_path_layout?(node, children) && children.all?(&.kind.path_segment?)
          raise ArgumentError.new("aggregate type Path requires source-owned PathSegment children")
        end
      when .self_type?
        raise ArgumentError.new("aggregate SelfType cannot carry children") unless children.empty?
      when .type_of?
        # typeof's expression is syntax-validated separately and is not a type-role edge.
      when .proc_type?
        inputs = children.first?
        unless children.size.in?(1, 2) && inputs && inputs.kind.proc_type_inputs?
          raise ArgumentError.new("aggregate ProcType requires one input list and an optional result")
        end
        collect_type_role_refs!(inputs, refs)
        if result = children[1]?
          unless result.kind.common_type_root? || result.kind.proc_type?
            raise ArgumentError.new("aggregate ProcType result must occupy one recursive type role")
          end
          collect_type_role_refs!(result, refs)
        end
      when .proc_type_inputs?
        children.each do |child|
          unless child.kind.common_type_root? || child.kind.proc_type?
            raise ArgumentError.new("aggregate ProcType inputs must occupy recursive type roles")
          end
          collect_type_role_refs!(child, refs)
        end
      when .grouped_type?, .nilable_type?, .pointer_type?
        child = children.first?
        unless children.size == 1 && child && (child.kind.common_type_root? || child.kind.proc_type?)
          raise ArgumentError.new("aggregate type wrapper requires one recursive type child")
        end
        collect_type_role_refs!(child, refs)
      when .static_array_type?
        element = children[0]?
        size = children[1]?
        unless children.size == 2 && element && element.kind.common_type_root? &&
               !proc_type_in_type_subtree?(element) && size
          raise ArgumentError.new("aggregate StaticArrayType requires one common element and one size argument without ProcType authority")
        end
        collect_type_role_refs!(element, refs)
        if size.kind.number_literal?
          raise ArgumentError.new("aggregate StaticArrayType numeric size must be a leaf") unless resolve_children(size).empty?
        elsif size.kind.common_type_root? && !proc_type_in_type_subtree?(size)
          collect_type_role_refs!(size, refs)
        else
          raise ArgumentError.new("aggregate StaticArrayType size must be a numeric leaf or recursive common type")
        end
      when .union_type?, .tuple_type?
        unless !children.empty? && children.all? { |child| child.kind.common_type_root? || child.kind.proc_type? }
          raise ArgumentError.new("aggregate composite type requires nonempty recursive type children")
        end
        children.each { |child| collect_type_role_refs!(child, refs) }
      when .generic_type?
        base = children.first?
        unless children.size >= 2 && base && base.kind.path?
          raise ArgumentError.new("aggregate GenericType requires a Path base and ordered arguments")
        end
        collect_type_role_refs!(base, refs)
        children.skip(1).each do |argument|
          if argument.kind.named_type_argument? || argument.kind.common_type_root? || argument.kind.proc_type?
            collect_type_role_refs!(argument, refs)
          elsif argument.kind.number_literal?
            raise ArgumentError.new("aggregate numeric generic arguments must be leaves") unless resolve_children(argument).empty?
          else
            raise ArgumentError.new("aggregate GenericType argument is outside the shared recursive type grammar")
          end
        end
      when .named_type_argument?
        value = children.first?
        unless children.size == 1 && value && (value.kind.common_type_root? || value.kind.proc_type?)
          raise ArgumentError.new("aggregate NamedTypeArgument requires one recursive type value")
        end
        collect_type_role_refs!(value, refs)
      else
        raise ArgumentError.new("aggregate type node is outside the shared recursive type grammar")
      end
    end

    private def proc_type_in_type_subtree?(root : SyntaxNode) : Bool
      pending = [root.ref]
      visited = [] of Int32
      until pending.empty?
        ref = pending.pop
        next if visited.includes?(ref.index.to_i32)
        visited << ref.index.to_i32
        node = @nodes[ref.index.to_i32]?
        return true unless node && node.ref == ref
        return true if node.kind.proc_type?
        next if node.kind.type_of?
        node.children.each { |child| pending << child }
      end
      false
    end

    private def macro_body_member?(kind : SyntaxNodeKind) : Bool
      kind.in?(
        SyntaxNodeKind::MacroExpression,
        SyntaxNodeKind::MacroOutputExpression,
        SyntaxNodeKind::MacroTemplateIf,
        SyntaxNodeKind::MacroTemplateUnless,
        SyntaxNodeKind::MacroTemplateFor,
        SyntaxNodeKind::MacroTemplateBegin,
      )
    end

    private def source_struct_discriminator?(node : SyntaxNode) : Bool
      source_word_at?(node.span.start_byte, "struct")
    end

    private def source_field_name_token_at?(start_byte : Int64, end_byte : Int64, spelling : String) : Bool
      @layout.identifier_token_at?(start_byte, end_byte, spelling)
    end

    private def source_word_at?(start_byte : Int64, spelling : String) : Bool
      return false unless @layout.keyword_matches_at?(start_byte, spelling)
      @layout.identifier_token_at?(start_byte, start_byte + spelling.bytesize.to_i64, spelling)
    end

    private def parent_node(index : Int32, parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]?
      return nil unless parent && parent >= 0
      @nodes[parent]?
    end

    private def resolve_children(node : SyntaxNode) : Array(SyntaxNode)
      node.children.map do |ref|
        child = @nodes[ref.index.to_i32]?
        raise ArgumentError.new("lib aggregate owner received an unresolved child") unless child && child.ref == ref
        child
      end
    end

    private def clean_metadata?(
      node : SyntaxNode,
      keep_name : Bool = false,
      keep_end : Bool = false,
      allow_struct : Bool = false,
    ) : Bool
      (keep_name || node.name.nil?) && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && (allow_struct || !node.is_struct) && !node.is_abstract && node.visibility.nil? &&
        (keep_end || node.end_span.nil?) && node.header_span.nil? && node.integer_literal.nil? && node.float_literal.nil? &&
        node.block_parameters.empty? && node.multi_assignment_layout.nil? && node.external_parameter_name.nil? && node.regex_options.nil?
    end
  end
end
