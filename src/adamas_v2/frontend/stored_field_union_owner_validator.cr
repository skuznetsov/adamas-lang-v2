module AdamasV2
  # Authenticates the deliberately narrow flat-Path union permission for an
  # instance-variable TypeDeclaration that is a direct nominal stored field.
  # The existing lexical index supplies real keyword spans; this validator
  # proves the owner/header/body corridors without changing other type slots.
  private class StoredFieldUnionOwnerValidator
    @layout : SyntaxSourceLayout
    @nominal_body_source_owner_fact : NominalBodySourceOwnerFact

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @nominal_body_source_owner_fact : NominalBodySourceOwnerFact,
    )
      @layout = SyntaxSourceLayout.new(@revision)
    end

    def validate!(
      declaration_index : Int32,
      slot : Int32?,
      type_root_index : Int32,
      crossed_generic_argument : Bool,
      composition_index : Int32,
      parent_index : Array(Int32),
    ) : Nil
      unless valid_stored_field_union?(declaration_index, slot, type_root_index, crossed_generic_argument,
               composition_index, parent_index)
        raise ArgumentError.new("stored-field union owner rejected the source or type corridor")
      end
    end

    private def valid_stored_field_union?(declaration_index : Int32, slot : Int32?, type_root_index : Int32,
                                          crossed_generic_argument : Bool, composition_index : Int32,
                                          parent_index : Array(Int32)) : Bool
      return false unless !crossed_generic_argument && slot == 1 && type_root_index == composition_index
      declaration = @nodes[declaration_index]?
      return false unless declaration && declaration.kind.type_declaration? && declaration.children.size == 2
      return false unless declaration.children[1].index == type_root_index

      target = @nodes[declaration.children[0].index.to_i32]?
      union = @nodes[type_root_index]?
      return false unless target && target.kind.instance_variable? && union && union.kind.union_type? &&
                          union.children.size >= 2 && union.children.all? { |ref| @nodes[ref.index.to_i32].kind.path? }

      target_name = target.name
      return false unless target_name && @layout.valid_instance_variable_spelling?(target_name) &&
                          @layout.span_matches?(target.span, target_name)
      return false unless declaration.span.start_byte == target.span.start_byte &&
                          declaration.span.end_byte == union.span.end_byte &&
                          @layout.line_terminator_free?(declaration.span.start_byte, declaration.span.end_byte) &&
                          valid_colon_gap?(target.span, union.span) && valid_flat_path_union_layout?(union)

      body_index = parent_index[declaration_index]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.nominal_body? && body.children.includes?(declaration.ref)

      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.last? == body.ref

      @nominal_body_source_owner_fact.valid_owner?(owner_index.to_i32)
    end

    private def valid_colon_gap?(target : SourceSpan, type : SourceSpan) : Bool
      colon = @layout.skip_horizontal_only(target.end_byte, type.start_byte)
      return false unless colon && colon < type.start_byte && @revision.byte_at(colon) == ':'.ord.to_u8
      after_colon = colon + 1
      return false if after_colon < type.start_byte && @revision.byte_at(after_colon) == ':'.ord.to_u8

      @layout.skip_horizontal_only(after_colon, type.start_byte) == type.start_byte
    end

    private def valid_flat_path_union_layout?(union : SyntaxNode) : Bool
      return false unless union.children.size >= 2
      return false unless union.children.all? do |ref|
                            arm = @nodes[ref.index.to_i32]?
                            arm && arm.kind.path?
                          end

      union.children.each_cons_pair do |left_ref, right_ref|
        left = @nodes[left_ref.index.to_i32]
        right = @nodes[right_ref.index.to_i32]
        pipe = @layout.skip_horizontal_only(left.span.end_byte, right.span.start_byte)
        return false unless pipe && pipe < right.span.start_byte && @revision.byte_at(pipe) == '|'.ord.to_u8 &&
                            @layout.skip_horizontal_only(pipe + 1, right.span.start_byte) == right.span.start_byte
      end
      true
    end
  end
end
