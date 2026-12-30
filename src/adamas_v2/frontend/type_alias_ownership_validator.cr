module AdamasV2
  # Rechecks that each alias occupies a source-authenticated root declaration
  # or direct module/class/lib member slot. Visibility changes the member
  # wrapper, not the TypeAlias declaration's own grammar or semantic identity.
  private class TypeAliasOwnershipValidator
    def initialize(
      @revision : SourceRevision,
      @root : NodeRef,
      @nodes : Array(SyntaxNode),
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @layout = SyntaxSourceLayout.new(@revision, @nodes, language_profile: @language_profile)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless parent_index.size == @nodes.size
        raise ArgumentError.new("TypeAlias parent index must cover the syntax arena")
      end

      @nodes.each_with_index do |node, index|
        next unless node.kind.type_alias?

        node.span.validate_for!(@revision)
        validate_type_alias_shape!(node)

        parent = parent_node(index, parent_index)
        if parent && parent.kind.visibility_modifier?
          validate_visibility_alias!(parent, node)
          wrapper_index = parent.ref.index.to_i32
          validate_declaration_slot!(parent, wrapper_index, parent_index)
        else
          validate_declaration_slot!(node, index, parent_index)
        end
      end
    end

    private def validate_declaration_slot!(declaration : SyntaxNode, index : Int32, parent_index : Array(Int32)) : Nil
      if declaration.ref == @root
        unless parent_index[index]? == -1
          raise ArgumentError.new("root TypeAlias must not have a parent")
        end
        return
      end

      parent = parent_node(index, parent_index)
      if parent && parent.ref == @root && parent.kind.expressions? &&
         parent_index[parent.ref.index.to_i32]? == -1 && parent.children.includes?(declaration.ref)
        return
      end

      if parent && parent.kind.lib_body?
        body_index = parent.ref.index.to_i32
        owner_index = parent_index[body_index]?
        owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
        unless declaration.kind.type_alias? && parent.children.includes?(declaration.ref) &&
               owner && owner.kind.lib_def? && owner.children.size == 2 && owner.children[1]? == parent.ref &&
               source_authenticated_lib_owner?(owner, parent)
          raise ArgumentError.new("TypeAlias must be a direct member of the source-authenticated final LibBody")
        end
        return
      end

      unless parent && parent.kind.nominal_body? && parent.children.includes?(declaration.ref)
        raise ArgumentError.new("TypeAlias must occupy a direct root, NominalBody, or LibBody declaration slot")
      end

      body_index = parent.ref.index.to_i32
      owner_index = parent_index[body_index]?
      owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
      unless owner && owner.children.last? == parent.ref && source_authenticated_nominal_owner?(owner, parent)
        raise ArgumentError.new("TypeAlias requires a source-authenticated final NominalBody of a ModuleDef or ClassDef")
      end
    end

    private def source_authenticated_nominal_owner?(owner : SyntaxNode, body : SyntaxNode) : Bool
      ending = owner.end_span
      return false unless ending && owner.span.start_byte < body.span.start_byte &&
                          body.span.end_byte <= ending.start_byte && owner.span.end_byte == ending.end_byte

      prefix_matches = if owner.kind.module_def?
                         !owner.is_struct && !owner.is_abstract &&
                           @layout.keyword_matches_at?(owner.span.start_byte, "module")
                       elsif owner.kind.class_def?
                         if owner.is_struct
                           struct_start = @layout.export_declaration_keyword_start(owner.span.start_byte, owner.span.end_byte, "struct") || owner.span.start_byte
                           !owner.is_abstract && @layout.keyword_matches_at?(struct_start, "struct")
                         elsif owner.is_abstract
                           source_authenticated_abstract_class_prefix?(owner, ending.start_byte)
                         else
                           @layout.keyword_matches_at?(owner.span.start_byte, "class")
                         end
                       else
                         false
                       end
      prefix_matches && @layout.keyword_matches_at?(ending.start_byte, "end")
    end

    private def source_authenticated_lib_owner?(owner : SyntaxNode, body : SyntaxNode) : Bool
      ending = owner.end_span
      return false unless ending && owner.children.size == 2 && owner.children[1]? == body.ref &&
                          owner.span.start_byte < body.span.start_byte && body.span.end_byte <= ending.start_byte &&
                          owner.span.end_byte == ending.end_byte
      @layout.keyword_matches_at?(owner.span.start_byte, "lib") &&
        @layout.keyword_matches_at?(ending.start_byte, "end")
    end

    private def source_authenticated_abstract_class_prefix?(owner : SyntaxNode, declaration_end : Int64) : Bool
      return false unless @layout.keyword_matches_at?(owner.span.start_byte, "abstract")
      if class_start = @layout.skip_complete_syntax_trivia(
           owner.span.start_byte + "abstract".bytesize.to_i64,
           declaration_end
         )
        class_start < declaration_end && @layout.keyword_matches_at?(class_start, "class")
      else
        false
      end
    end

    private def validate_visibility_alias!(wrapper : SyntaxNode, alias_node : SyntaxNode) : Nil
      visibility = wrapper.visibility
      keyword = if visibility.try(&.private?) == true
                  "private"
                elsif visibility.try(&.protected?) == true
                  "protected"
                else
                  ""
                end
      unless !keyword.empty? && wrapper.children == [alias_node.ref] && wrapper.name.nil? && wrapper.value.nil? &&
             wrapper.call_form.nil? && wrapper.name_span.nil? && !wrapper.path_is_absolute && !wrapper.is_struct &&
             !wrapper.is_abstract && wrapper.end_span.nil? && wrapper.header_span.nil? &&
             wrapper.span.start_byte < alias_node.span.start_byte && wrapper.span.end_byte == alias_node.span.end_byte &&
             @layout.keyword_matches_at?(wrapper.span.start_byte, keyword) &&
             @layout.skip_complete_syntax_trivia(wrapper.span.start_byte + keyword.bytesize.to_i64,
               alias_node.span.start_byte) == alias_node.span.start_byte
        raise ArgumentError.new("TypeAlias visibility wrapper must own one source-matching private/protected alias")
      end
    end

    private def validate_type_alias_shape!(node : SyntaxNode) : Nil
      children = node.children.map do |ref|
        child = node_for_ref(ref)
        child || raise ArgumentError.new("TypeAlias child is outside the syntax arena")
      end
      unless neutral_type_alias_node?(node) && children.size == 2 &&
             valid_name_path?(children.first) && valid_alias_value?(children.last) &&
             @layout.valid_type_alias_layout?(node, children)
        raise ArgumentError.new("TypeAlias source roles must be [one unqualified Path, recursive type]")
      end
    end

    private def parent_node(index : Int32, parent_index : Array(Int32)) : SyntaxNode?
      parent = parent_index[index]?
      return nil unless parent && parent >= 0
      @nodes[parent]?
    end

    private def valid_name_path?(node : SyntaxNode) : Bool
      return false unless neutral_path_node?(node) && !node.path_is_absolute && node.children.size == 1
      valid_path_node?(node)
    end

    private def valid_alias_value?(node : SyntaxNode) : Bool
      return valid_path_node?(node) if node.kind.path?
      node.kind.common_type_root? || node.kind.proc_type?
    end

    private def valid_path_node?(node : SyntaxNode) : Bool
      return false unless neutral_path_node?(node) && node.children.size >= 1

      segments = node.children.map do |ref|
        child = node_for_ref(ref)
        return false unless child && child.kind.path_segment? && child.children.empty?
        name = child.name
        return false unless name
        return false unless @layout.span_matches?(child.span, name)
        child
      end
      @layout.valid_constant_path_layout?(node, segments)
    end

    private def neutral_type_alias_node?(node : SyntaxNode) : Bool
      node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.path_is_absolute && !node.is_struct && !node.is_abstract && node.visibility.nil? &&
        node.end_span.nil? && node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def neutral_path_node?(node : SyntaxNode) : Bool
      node.kind.path? && node.name.nil? && node.value.nil? && node.call_form.nil? && node.name_span.nil? &&
        !node.is_struct && !node.is_abstract && node.visibility.nil? && node.end_span.nil? &&
        node.integer_literal.nil? && node.block_parameters.empty? && node.header_span.nil?
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
