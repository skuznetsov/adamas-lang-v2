module AdamasV2
  # Authenticates source-owned routes to file-root statements and direct
  # receiver-free MethodBody statements. It proves only structural ownership;
  # callers decide which member kinds their feature admits.
  private class StatementSourceRoutes
    @root_members_checked : Bool
    @root_members_cache : Array(NodeRef)?
    @root_member_index_cache : Hash(NodeRef, Bool)?
    @nominal_body_cache : Hash(Int32, Bool)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
      @layout : SyntaxSourceLayout,
      @sequence : StatementSequenceSource,
    )
      @root_members_checked = false
      @root_members_cache = nil
      @root_member_index_cache = nil
      @nominal_body_cache = Hash(Int32, Bool).new
    end

    # Returns direct source-ordered root members after authenticating the
    # complete file corridor. The root may be a singleton node or an
    # Expressions sequence; empty Expressions preserve an empty result.
    def root_members : Array(NodeRef)?
      ensure_root_members
      @root_members_cache.try(&.dup)
    end

    private def root_member?(ref : NodeRef) : Bool
      ensure_root_members
      if index = @root_member_index_cache
        index.has_key?(ref)
      else
        false
      end
    end

    private def ensure_root_members : Nil
      unless @root_members_checked
        @root_members_cache = compute_root_members
        if members = @root_members_cache
          index = Hash(NodeRef, Bool).new
          members.each { |member| index[member] = true }
          @root_member_index_cache = index
        end
        @root_members_checked = true
      end
      nil
    end

    # Returns direct source-ordered statements from a method's MethodBody only
    # when its receiver shape and every declaration owner up to the file root
    # are source-authentic. NominalBody traversal proves the enclosing route;
    # it does not admit arbitrary nominal-body members.
    def method_body_members(method_index : Int32, parent_index : Array(Int32)) : Array(NodeRef)?
      return nil unless valid_parent_index?(parent_index)
      method = node_at(method_index)
      return nil unless method && method.kind.method_def? && (method.children.size == 2 || method.children.size == 3)

      receiver = nil.as(SyntaxNode?)
      signature_slot = 0
      if method.children.size == 3
        receiver = child_of(method, 0, method_index, parent_index)
        return nil unless receiver && receiver.kind.method_self_receiver?
        signature_slot = 1
      end

      signature = child_of(method, signature_slot, method_index, parent_index)
      body = child_of(method, signature_slot + 1, method_index, parent_index)
      return nil unless signature && signature.kind.method_signature? && body && body.kind.method_body?
      return nil unless valid_method_body_source?(method, receiver, signature, body)

      members = method_body_content_members(body, parent_index)
      return nil unless members
      return nil unless valid_declaration_route_to_root(method_index, parent_index, 0)

      members
    rescue ArgumentError
      nil
    end

    private def compute_root_members : Array(NodeRef)?
      @root.owner.validate_for!(@revision)
      @root.validate_for!(@root.owner, @nodes.size.to_i64)
      root = node_for(@root, @root.owner)
      return nil unless root

      members = @sequence.direct_members(root)
      return nil unless members
      return nil unless members.all? { |ref| !node_for(ref, @root.owner).nil? }

      if members.empty?
        return nil unless root.span.start_byte == root.span.end_byte &&
                          @layout.skip_complete_control_separators(0_i64, @revision.byte_size) == @revision.byte_size
        return members
      end

      first = node_for(members.first, @root.owner)
      last = node_for(members.last, @root.owner)
      return nil unless first && last &&
                        @layout.skip_complete_control_separators(0_i64, first.span.start_byte) == first.span.start_byte

      consumed_end = @layout.expression_consumed_end(last) do |ref|
        node_for(ref, @root.owner)
      end
      return nil unless consumed_end && last.span.end_byte <= consumed_end && consumed_end <= @revision.byte_size &&
                        @layout.skip_complete_control_separators(consumed_end, @revision.byte_size) == @revision.byte_size
      members
    rescue ArgumentError
      nil
    end

    private def valid_method_body_source?(
      method : SyntaxNode,
      receiver : SyntaxNode?,
      signature : SyntaxNode,
      body : SyntaxNode,
    ) : Bool
      name = method.name
      name_span = method.name_span
      ending = method.end_span
      return false unless name && name_span && ending

      method.span.validate_for!(@revision)
      signature.span.validate_for!(@revision)
      body.span.validate_for!(@revision)
      receiver.try(&.span.validate_for!(@revision))
      name_span.validate_for!(@revision)
      ending.validate_for!(@revision)
      return false unless @layout.span_matches_at?(method.span.start_byte, "def") &&
                          @layout.span_matches?(name_span, name) &&
                          @layout.span_matches?(ending, "end") &&
                          method.span.end_byte == ending.end_byte &&
                          @layout.span_matches_at?(method.span.end_byte - 3, "end")

      name_start = if receiver
                     return false unless receiver.kind.method_self_receiver? &&
                                         @layout.span_matches?(receiver.span, "self")
                     receiver_start = @layout.skip_syntax_trivia(method.span.start_byte + 3, receiver.span.start_byte)
                     return false unless receiver_start == receiver.span.start_byte
                     dot = @layout.skip_syntax_trivia(receiver.span.end_byte, name_span.start_byte)
                     return false unless dot && dot < name_span.start_byte &&
                                         @revision.byte_at(dot) == '.'.ord.to_u8
                     @layout.skip_syntax_trivia(dot + 1, name_span.start_byte)
                   else
                     @layout.skip_syntax_trivia(method.span.start_byte + 3, name_span.start_byte)
                   end
      return false unless name_start == name_span.start_byte &&
                          name_span.start_byte < name_span.end_byte &&
                          name_span.end_byte <= signature.span.start_byte &&
                          @layout.skip_syntax_trivia(name_span.end_byte, signature.span.start_byte) == signature.span.start_byte

      return false unless signature.span.end_byte <= body.span.start_byte &&
                          @layout.complete_statement_separator_gap?(signature.span.end_byte, body.span.start_byte)

      content = if body.children.empty?
                  return body.span.start_byte == ending.start_byte && body.span.end_byte == ending.start_byte &&
                    @layout.skip_complete_control_separators(body.span.end_byte, ending.start_byte) == ending.start_byte
                else
                  return false unless body.children.size == 1
                  child = child_of(body, 0, body.ref.index.to_i32, nil)
                  return false unless child && child.span == body.span
                  child
                end

      content_end = @layout.expression_consumed_end(content) do |ref|
        node_for(ref, @root.owner)
      end
      !!content_end && content.span.end_byte <= content_end && content_end <= ending.start_byte &&
        @layout.skip_complete_control_separators(content_end, ending.start_byte) == ending.start_byte
    end

    private def method_body_content_members(body : SyntaxNode, parent_index : Array(Int32)) : Array(NodeRef)?
      return [] of NodeRef if body.children.empty?
      return nil unless body.children.size == 1

      content_ref = body.children.first
      content = node_for(content_ref, @root.owner)
      return nil unless content && parent_index[content_ref.index.to_i32]? == body.ref.index.to_i32

      members = @sequence.direct_members(content)
      return nil unless members
      if content.kind.expressions? || content.kind.nominal_body?
        content_index = content.ref.index.to_i32
        members.each do |member_ref|
          return nil unless node_for(member_ref, @root.owner) && parent_index[member_ref.index.to_i32]? == content_index
        end
      end
      members
    end

    private def valid_declaration_route_to_root(
      declaration_index : Int32,
      parent_index : Array(Int32),
      depth : Int32,
    ) : Bool
      return false if depth > @nodes.size
      declaration = node_at(declaration_index)
      return false unless declaration &&
                          declaration.kind.in?(SyntaxNodeKind::MethodDef, SyntaxNodeKind::ClassDef,
                            SyntaxNodeKind::ModuleDef, SyntaxNodeKind::EnumDef)

      member_index = declaration_index
      parent = parent_index[declaration_index]?
      return false unless parent
      wrapper_node = parent >= 0 ? node_at(parent) : nil
      if wrapper_node.try(&.kind.visibility_modifier?) == true
        return false unless wrapper_node && valid_visibility_wrapper?(wrapper_node, declaration) &&
                            parent_index[declaration_index]? == parent
        member_index = parent
      end

      valid_declaration_member_route(member_index, parent_index, depth)
    end

    private def valid_declaration_member_route(
      member_index : Int32,
      parent_index : Array(Int32),
      depth : Int32,
    ) : Bool
      return false if depth > @nodes.size
      member = node_at(member_index)
      return false unless member
      parent = parent_index[member_index]?
      return false unless parent

      root_index = @root.index.to_i32
      if parent == root_index
        return root_member?(member.ref)
      end
      if parent < 0
        return member_index == root_index && root_member?(member.ref)
      end

      body = node_at(parent)
      return false unless body && parent_index[member_index]? == parent &&
                          (body.kind.nominal_body? || body.kind.enum_body?)
      owner_index = parent_index[parent]?
      return false unless owner_index && owner_index >= 0
      owner = node_at(owner_index)
      return false unless owner && owner.children.last? == body.ref
      if body.kind.enum_body?
        # The declaration validator has checked the frame of the enum and
        # the separators between its members.
        return false unless owner.kind.enum_def? && body.children.includes?(member.ref)
      else
        return false unless owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                            valid_nominal_body_source_sequence(parent, owner_index)
      end

      valid_declaration_route_to_root(owner_index, parent_index, depth + 1)
    end

    private def valid_nominal_body_source_sequence(body_index : Int32, owner_index : Int32) : Bool
      cached = @nominal_body_cache[body_index]?
      return cached unless cached.nil?

      result = compute_nominal_body_source_sequence(body_index, owner_index)
      @nominal_body_cache[body_index] = result
      result
    end

    private def compute_nominal_body_source_sequence(body_index : Int32, owner_index : Int32) : Bool
      body = node_at(body_index)
      owner = node_at(owner_index)
      return false unless body && body.kind.nominal_body? && owner &&
                          owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.size >= 2 && owner.children.last? == body.ref

      ending = owner.end_span
      return false unless ending
      owner.span.validate_for!(@revision)
      body.span.validate_for!(@revision)
      ending.validate_for!(@revision)
      return false unless owner.span.end_byte == ending.end_byte && @layout.span_matches?(ending, "end") &&
                          @layout.span_matches_at?(owner.span.end_byte - 3, "end") &&
                          valid_nominal_owner_keyword?(owner)

      header_ref = owner.children[owner.children.size - 2]?
      header = header_ref.try { |ref| node_for(ref, @root.owner) }
      return false unless header && header.span.end_byte <= ending.start_byte

      members = @sequence.direct_members(body)
      return false unless members
      if members.empty?
        return body.span.start_byte == ending.start_byte && body.span.end_byte == ending.start_byte &&
          @layout.complete_statement_separator_gap?(header.span.end_byte, ending.start_byte)
      end

      first = node_for(members.first, @root.owner)
      last = node_for(members.last, @root.owner)
      return false unless first && last &&
                          @layout.complete_statement_separator_gap?(header.span.end_byte, first.span.start_byte)
      consumed_end = @layout.expression_consumed_end(last) do |ref|
        node_for(ref, @root.owner)
      end
      !!consumed_end && consumed_end <= ending.start_byte &&
        @layout.skip_complete_control_separators(consumed_end, ending.start_byte) == ending.start_byte
    end

    private def valid_nominal_owner_keyword?(owner : SyntaxNode) : Bool
      if owner.kind.module_def?
        @layout.keyword_matches_at?(owner.span.start_byte, "module")
      elsif owner.kind.class_def?
        if owner.is_struct
          !owner.is_abstract && @layout.keyword_matches_at?(owner.span.start_byte, "struct")
        elsif owner.is_abstract
          return false unless @layout.keyword_matches_at?(owner.span.start_byte, "abstract")
          class_start = @layout.skip_complete_syntax_trivia(owner.span.start_byte + "abstract".bytesize, owner.span.end_byte)
          !!class_start && @layout.keyword_matches_at?(class_start, "class")
        else
          @layout.keyword_matches_at?(owner.span.start_byte, "class")
        end
      else
        false
      end
    end

    private def valid_visibility_wrapper?(wrapper : SyntaxNode, child : SyntaxNode) : Bool
      visibility = wrapper.visibility
      return false unless wrapper.kind.visibility_modifier? && wrapper.children.size == 1 &&
                          wrapper.children.first == child.ref && visibility &&
                          (visibility.private? || visibility.protected?) && wrapper.name.nil? &&
                          wrapper.value.nil? && wrapper.call_form.nil? && wrapper.name_span.nil? &&
                          !wrapper.path_is_absolute && !wrapper.is_struct && !wrapper.is_abstract &&
                          wrapper.end_span.nil? && wrapper.integer_literal.nil? && wrapper.block_parameters.empty? &&
                          wrapper.header_span.nil? && wrapper.span.end_byte == child.span.end_byte

      keyword = visibility.private? ? "private" : "protected"
      child_keyword = if child.kind.method_def?
                        "def"
                      elsif child.kind.module_def?
                        "module"
                      elsif child.kind.class_def? && child.is_abstract
                        "abstract"
                      elsif child.kind.class_def? && child.is_struct
                        "struct"
                      elsif child.kind.class_def?
                        "class"
                      elsif child.kind.enum_def?
                        "enum"
                      else
                        return false
                      end
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)

      keyword_end = wrapper.span.start_byte + keyword.bytesize.to_i64
      child.span.start_byte > keyword_end &&
        @layout.skip_horizontal_only(keyword_end, child.span.start_byte) == child.span.start_byte &&
        @layout.keyword_matches_at?(child.span.start_byte, child_keyword)
    end

    private def valid_parent_index?(parent_index : Array(Int32)) : Bool
      @root.owner.validate_for!(@revision)
      @root.validate_for!(@root.owner, @nodes.size.to_i64)
      parent_index.size == @nodes.size && node_for(@root, @root.owner) != nil
    rescue ArgumentError
      false
    end

    private def child_of(
      parent : SyntaxNode,
      slot : Int32,
      parent_index : Int32,
      parents : Array(Int32)?,
    ) : SyntaxNode?
      ref = parent.children[slot]?
      return nil unless ref
      child = node_for(ref, @root.owner)
      return nil unless child
      if index = parents
        return nil unless index[ref.index.to_i32]? == parent_index
      end
      child
    end

    private def node_at(index : Int32) : SyntaxNode?
      return nil if index < 0
      node = @nodes[index]?
      node if node && node.ref.owner == @root.owner && node.ref.index == index.to_i64
    end

    private def node_for(ref : NodeRef, owner : ArenaId) : SyntaxNode?
      ref.validate_for!(owner, @nodes.size.to_i64)
      return nil if ref.index < 0
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end
  end
end
