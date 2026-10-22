module AdamasV2
  # Keeps MultiAssign at the measured file-root and receiver-free MethodBody
  # statement slots. Parent links alone are insufficient: each route also
  # proves its source member boundary back to the file root.
  private class MultiAssignmentOwnershipValidator
    FAILURE_PREFIX = "MultiAssign owner:"

    @layout : SyntaxSourceLayout
    @file_root_sequence_cache : Bool?
    @method_body_sequence_cache : Hash(Int32, Tuple(Bool, Hash(Int32, Bool)))
    @method_owner_cache : Hash(Int32, Bool)
    @nominal_body_sequence_cache : Hash(Int32, Bool)

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @root : NodeRef,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @file_root_sequence_cache = nil
      @method_body_sequence_cache = Hash(Int32, Tuple(Bool, Hash(Int32, Bool))).new
      @method_owner_cache = Hash(Int32, Bool).new
      @nominal_body_sequence_cache = Hash(Int32, Bool).new
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      unless parent_index.size == @nodes.size && @root.index >= 0 && @root.index < @nodes.size
        reject!("parent index and root must identify this syntax arena")
      end

      nominal_method_owner = ReceiverFreeNominalMethodOwnerValidator.new(@nodes, @layout)
      @nodes.each_with_index do |node, index|
        next unless node.kind.multi_assign?
        unless valid_file_root_statement?(index.to_i32, parent_index) ||
               valid_method_body_statement?(index.to_i32, parent_index, nominal_method_owner)
          reject!("MultiAssign must be a file-root or direct receiver-free MethodBody statement")
        end
      end
    end

    private def valid_file_root_statement?(index : Int32, parent_index : Array(Int32)) : Bool
      root_index = @root.index.to_i32
      return valid_file_root_sequence? if index == root_index

      parent = parent_index[index]?
      return false unless parent == root_index && @nodes[root_index].kind.expressions?
      valid_file_root_sequence?
    end

    private def valid_file_root_sequence? : Bool
      cached = @file_root_sequence_cache
      return cached unless cached.nil?

      @file_root_sequence_cache = compute_file_root_sequence
      @file_root_sequence_cache.not_nil!
    end

    private def compute_file_root_sequence : Bool
      root = @nodes[@root.index.to_i32]?
      return false unless root

      members = if root.kind.expressions?
                  root.children.map { |ref| node_for_ref(ref) || return false }
                else
                  [root]
                end
      return false if members.empty?

      first = members.first
      last = members.last
      return false unless first && last &&
                          @layout.skip_complete_control_separators(0_i64, first.span.start_byte) == first.span.start_byte &&
                          @layout.skip_complete_control_separators(last.span.end_byte, @revision.byte_size) == @revision.byte_size

      if root.kind.expressions?
        return false unless root.span.start_byte == first.span.start_byte && root.span.end_byte == last.span.end_byte
      end

      members.each_cons_pair do |left, right|
        return false unless left.span.end_byte <= right.span.start_byte &&
                            @layout.complete_statement_separator_gap?(left.span.end_byte, right.span.start_byte)
      end
      true
    end

    private def valid_method_body_statement?(
      index : Int32,
      parent_index : Array(Int32),
      nominal_method_owner : ReceiverFreeNominalMethodOwnerValidator,
    ) : Bool
      body_index = direct_method_body_index(index, parent_index)
      return false if body_index < 0

      method_index = parent_index[body_index]?
      return false unless method_index && method_index >= 0
      method = @nodes[method_index]?
      return false unless method && valid_receiver_free_method_shape?(method, body_index)
      return false unless valid_method_body_source_sequence?(method, body_index, index)

      cached_owner = @method_owner_cache[method_index]?
      return cached_owner unless cached_owner.nil?

      # `valid?` proves method topology and an authored visibility wrapper.
      # The complete cached source sequences below authenticate the member
      # prefix without re-indexing the nominal body for every assignment.
      owner_valid = if nominal_method_owner.valid?(method_index, parent_index, allow_visibility_wrapper: true)
                      valid_method_nominal_owner_chain?(method_index, parent_index)
                    else
                      valid_free_method_root_owner?(method_index, parent_index)
                    end
      @method_owner_cache[method_index] = owner_valid
      owner_valid
    end

    private def direct_method_body_index(index : Int32, parent_index : Array(Int32)) : Int32
      parent = parent_index[index]?
      return -1 unless parent && parent >= 0
      immediate = @nodes[parent]?
      return -1 unless immediate

      if immediate.kind.method_body?
        return parent if immediate.children.size == 1 && immediate.children.first.index.to_i32 == index
        return -1
      end
      return -1 unless immediate.kind.expressions?

      body_index = parent_index[parent]?
      return -1 unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return -1 unless body && body.kind.method_body? && body.children.size == 1 &&
                       body.children.first == immediate.ref
      body_index
    end

    private def valid_receiver_free_method_shape?(method : SyntaxNode, body_index : Int32) : Bool
      children = method.children
      return false unless method.kind.method_def? && children.size == 2

      signature = node_for_ref(children[0])
      body = node_for_ref(children[1])
      signature.try(&.kind.method_signature?) == true && body.try(&.kind.method_body?) == true &&
        children[1].index.to_i32 == body_index
    end

    private def valid_method_body_source_sequence?(
      method : SyntaxNode,
      body_index : Int32,
      target_index : Int32,
    ) : Bool
      cached = @method_body_sequence_cache[body_index]?
      unless cached
        cached = compute_method_body_source_sequence(method, body_index)
        @method_body_sequence_cache[body_index] = cached
      end
      cached[0] && cached[1].has_key?(target_index)
    end

    private def compute_method_body_source_sequence(
      method : SyntaxNode,
      body_index : Int32,
    ) : Tuple(Bool, Hash(Int32, Bool))
      signature_ref = method.children[0]?
      body = @nodes[body_index]?
      ending = method.end_span
      return {false, Hash(Int32, Bool).new} unless signature_ref && body && ending && body.children.size == 1

      signature = node_for_ref(signature_ref)
      return {false, Hash(Int32, Bool).new} unless signature && signature.kind.method_signature?
      body_root = node_for_ref(body.children.first)
      return {false, Hash(Int32, Bool).new} unless body_root

      statements = [] of SyntaxNode
      if body_root.kind.expressions?
        body_root.children.each do |ref|
          statement = node_for_ref(ref)
          return {false, Hash(Int32, Bool).new} unless statement
          statements << statement
        end
      else
        statements << body_root
      end
      return {false, Hash(Int32, Bool).new} if statements.empty?
      members = Hash(Int32, Bool).new
      statements.each { |statement| members[statement.ref.index.to_i32] = true }
      return {false, members} unless body.span.start_byte == statements.first.span.start_byte &&
                                     body.span.end_byte == statements.last.span.end_byte
      if body_root.kind.expressions?
        return {false, members} unless body_root.span.start_byte == statements.first.span.start_byte &&
                                       body_root.span.end_byte == statements.last.span.end_byte
      end

      return {false, members} unless @layout.complete_statement_separator_gap?(signature.span.end_byte, statements.first.span.start_byte)
      statements.each_cons_pair do |left, right|
        return {false, members} unless left.span.end_byte <= right.span.start_byte &&
                                       @layout.complete_statement_separator_gap?(left.span.end_byte, right.span.start_byte)
      end
      {@layout.complete_statement_separator_gap?(statements.last.span.end_byte, ending.start_byte), members}
    end

    private def valid_method_nominal_owner_chain?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method

      member_index = method_index
      method_parent = parent_index[method_index]?
      return false unless method_parent
      if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
        return false unless valid_visibility_wrapper?(@nodes[method_parent], method)
        member_index = method_parent
      end

      body_index = parent_index[member_index]?
      return false unless body_index && body_index >= 0
      nominal_body = @nodes[body_index]?
      return false unless nominal_body && nominal_body.kind.nominal_body?

      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.last? == nominal_body.ref
      return false unless valid_nominal_body_member_sequence?(body_index, parent_index)
      valid_nominal_owner_chain_to_root?(owner_index, parent_index, 0)
    end

    private def valid_nominal_owner_chain_to_root?(
      owner_index : Int32,
      parent_index : Array(Int32),
      depth : Int32,
    ) : Bool
      return false if depth > @nodes.size
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef)

      member_index = owner_index
      owner_parent = parent_index[owner_index]?
      return false unless owner_parent
      if owner_parent >= 0 && @nodes[owner_parent].kind.visibility_modifier?
        return false unless valid_visibility_wrapper?(@nodes[owner_parent], owner)
        member_index = owner_parent
        owner_parent = parent_index[member_index]?
        return false unless owner_parent
      end

      root_index = @root.index.to_i32
      if owner_parent < 0 || owner_parent == root_index
        return valid_file_root_statement?(member_index, parent_index)
      end

      body = @nodes[owner_parent]?
      return false unless body && body.kind.nominal_body? && parent_index[member_index]? == owner_parent
      return false unless valid_nominal_body_member_sequence?(owner_parent, parent_index)

      enclosing_owner_index = parent_index[owner_parent]?
      return false unless enclosing_owner_index && enclosing_owner_index >= 0
      enclosing_owner = @nodes[enclosing_owner_index]?
      return false unless enclosing_owner && enclosing_owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          enclosing_owner.children.last? == body.ref
      valid_nominal_owner_chain_to_root?(enclosing_owner_index, parent_index, depth + 1)
    end

    private def valid_nominal_body_member_sequence?(body_index : Int32, parent_index : Array(Int32)) : Bool
      cached = @nominal_body_sequence_cache[body_index]?
      return cached unless cached.nil?

      result = compute_nominal_body_member_sequence(body_index, parent_index)
      @nominal_body_sequence_cache[body_index] = result
      result
    end

    private def compute_nominal_body_member_sequence(body_index : Int32, parent_index : Array(Int32)) : Bool
      body = @nodes[body_index]?
      return false unless body && body.kind.nominal_body? && !body.children.empty?
      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.last? == body.ref && owner.children.size >= 2

      members = body.children.map { |ref| node_for_ref(ref) || return false }
      header_end = node_for_ref(owner.children[owner.children.size - 2]).try(&.span.end_byte)
      first = members.first
      last = members.last
      return false unless header_end && first && last && body.span.start_byte == first.span.start_byte &&
                          body.span.end_byte == last.span.end_byte &&
                          @layout.complete_statement_separator_gap?(header_end, first.span.start_byte)
      members.each_cons_pair do |left, right|
        return false unless left.span.end_byte <= right.span.start_byte &&
                            @layout.complete_statement_separator_gap?(left.span.end_byte, right.span.start_byte)
      end
      true
    end

    private def valid_free_method_root_owner?(method_index : Int32, parent_index : Array(Int32)) : Bool
      method = @nodes[method_index]?
      return false unless method
      member_index = method_index
      method_parent = parent_index[method_index]?
      return false unless method_parent
      if method_parent >= 0 && @nodes[method_parent].kind.visibility_modifier?
        return false unless valid_visibility_wrapper?(@nodes[method_parent], method)
        member_index = method_parent
      end
      valid_file_root_statement?(member_index, parent_index)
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
                      else
                        return false
                      end
      return false unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)

      keyword_end = wrapper.span.start_byte + keyword.bytesize.to_i64
      child.span.start_byte > keyword_end &&
        @layout.skip_horizontal_only(keyword_end, child.span.start_byte) == child.span.start_byte &&
        @layout.keyword_matches_at?(child.span.start_byte, child_keyword)
    end

    private def node_for_ref(ref : NodeRef) : SyntaxNode?
      return nil if ref.index < 0 || ref.index >= @nodes.size
      node = @nodes[ref.index.to_i32]?
      node if node && node.ref == ref
    end

    private def reject!(detail : String) : NoReturn
      raise ArgumentError.new("#{FAILURE_PREFIX} #{detail}")
    end
  end
end
