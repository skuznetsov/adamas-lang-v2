module AdamasV2
  # Proves that every Path-target Assign is either a direct nominal constant
  # member or a direct constant member of the final authenticated LibBody.
  # This pass runs only after parent uniqueness and reachability are established.
  private class ConstantAssignmentOwnershipValidator
    def initialize(@revision : SourceRevision, @nodes : Array(SyntaxNode))
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.assign?

        parent = parent_index[index]
        target_ref = node.children.first?
        target = target_ref ? @nodes[target_ref.index.to_i32] : nil
        if parent >= 0 && @nodes[parent].kind.visibility_modifier?
          # Visibility can wrap an ordinary local assignment in expression
          # context. Only Path targets are nominal constant declarations.
          next unless target && target.kind.path?

          validate_visibility_assignment!(index, parent, target, parent_index)
        elsif target && target.kind.path?
          if parent >= 0 && @nodes[parent].kind.lib_body?
            validate_lib_assignment_owner!(index, parent, parent_index)
          else
            validate_direct_assignment_owner!(index, parent, parent_index)
          end
        end
      end
    end

    private def validate_visibility_assignment!(assignment_index : Int32, wrapper_index : Int32, target : SyntaxNode?, parent_index : Array(Int32)) : Nil
      assignment = @nodes[assignment_index]
      unless target && target.kind.path?
        raise ArgumentError.new("nominal constant visibility wrapper requires a Path target")
      end
      validate_nominal_assignment_layout!(assignment, target)

      wrapper = @nodes[wrapper_index]
      visibility = wrapper.visibility
      unless visibility && (visibility.private? || visibility.protected?)
        raise ArgumentError.new("nominal constant visibility wrapper requires declared private/protected metadata")
      end
      keyword = visibility.private? ? "private" : "protected"
      unless @layout.keyword_matches_at?(wrapper.span.start_byte, keyword)
        raise ArgumentError.new("nominal constant visibility wrapper requires source-matching private/protected metadata")
      end
      unless @layout.skip_horizontal_only(wrapper.span.start_byte + keyword.bytesize, target.span.start_byte) == target.span.start_byte
        raise ArgumentError.new("nominal constant visibility wrapper requires a horizontal-only keyword gap")
      end

      body_index = parent_index[wrapper_index]
      validate_final_nominal_body_owner!(body_index, wrapper, "nominal constant visibility wrapper requires a direct final ClassDef/ModuleDef NominalBody owner", parent_index)
      raise ArgumentError.new("nominal constant visibility wrapper must directly contain its Assign") unless wrapper.children.first? == assignment.ref
    end

    private def validate_direct_assignment_owner!(assignment_index : Int32, body_index : Int32, parent_index : Array(Int32)) : Nil
      assignment = @nodes[assignment_index]
      target_ref = assignment.children.first?
      value_ref = assignment.children.last?
      target = target_ref ? @nodes[target_ref.index.to_i32] : nil
      value = value_ref ? @nodes[value_ref.index.to_i32] : nil
      unless target && value
        raise ArgumentError.new("Assign nodes require a source-owned variable target, value, and no payload")
      end
      validate_nominal_assignment_layout!(assignment, target)
      validate_final_nominal_body_owner!(body_index, assignment, "nominal constant Assign requires a direct final ClassDef/ModuleDef NominalBody owner", parent_index)
    end

    private def validate_lib_assignment_owner!(assignment_index : Int32, body_index : Int32, parent_index : Array(Int32)) : Nil
      assignment = @nodes[assignment_index]
      target_ref = assignment.children.first?
      value_ref = assignment.children.last?
      target = target_ref ? @nodes[target_ref.index.to_i32] : nil
      value = value_ref ? @nodes[value_ref.index.to_i32] : nil
      message = "lib constant Assign requires a direct final LibDef LibBody owner"
      unless assignment.children.size == 2 && target && target.kind.path? && !target.path_is_absolute && value &&
             @layout.valid_constant_path_layout?(target, target.children.map { |child| @nodes[child.index.to_i32] })
        raise ArgumentError.new(message)
      end

      body = @nodes[body_index]?
      owner_index = body_index >= 0 ? parent_index[body_index]? : nil
      owner = owner_index && owner_index >= 0 ? @nodes[owner_index]? : nil
      unless body && body.kind.lib_body? && parent_index[assignment_index] == body_index &&
             owner && owner.kind.lib_def? && owner.children.size == 2 && owner.children[1]? == body.ref
        raise ArgumentError.new(message)
      end
    end

    private def validate_nominal_assignment_layout!(assignment : SyntaxNode, target : SyntaxNode) : Nil
      value_ref = assignment.children.last?
      value = value_ref ? @nodes[value_ref.index.to_i32] : nil
      unless value && @layout.valid_horizontal_assignment_layout?(assignment.span, target.span, value.span)
        raise ArgumentError.new("Assign nodes require a source-owned variable target, value, and no payload")
      end
    end

    private def validate_final_nominal_body_owner!(body_index : Int32, member : SyntaxNode, message : String, parent_index : Array(Int32)) : Nil
      unless body_index >= 0 && @nodes[body_index].kind.nominal_body?
        raise ArgumentError.new(message)
      end

      body = @nodes[body_index]
      owner_index = parent_index[body_index]
      unless owner_index >= 0 && @nodes[owner_index].kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
             @nodes[owner_index].children.last? == body.ref
        raise ArgumentError.new(message)
      end
      unless parent_index[member.ref.index.to_i32] == body_index
        raise ArgumentError.new(message)
      end
    end
  end
end
