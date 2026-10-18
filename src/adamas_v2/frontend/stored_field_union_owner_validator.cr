require "set"

module AdamasV2
  # Authenticates the deliberately narrow flat-Path union permission for an
  # instance-variable TypeDeclaration that is a direct nominal stored field.
  # The existing lexical index supplies real keyword spans; this validator
  # proves the owner/header/body corridors without changing other type slots.
  private class StoredFieldUnionOwnerValidator
    KEYWORDS = {"abstract", "class", "end", "module", "struct"}

    @layout : SyntaxSourceLayout
    @source_index : NamedCallArgumentsSourceIndex
    @keyword_ranges : Hash(String, Set(Tuple(Int64, Int64)))?
    @keyword_inventory_complete : Bool?
    @nominal_owner_cache : Hash(Int32, Bool)?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @keyword_ranges = nil
      @keyword_inventory_complete = nil
      @nominal_owner_cache = nil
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

      valid_nominal_owner_cached?(owner_index.to_i32)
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

    private def valid_nominal_owner_cached?(owner_index : Int32) : Bool
      cache = @nominal_owner_cache
      if cache.nil?
        cache = {} of Int32 => Bool
        @nominal_owner_cache = cache
      end
      cache = cache.not_nil!
      return cache[owner_index] if cache.has_key?(owner_index)

      cache[owner_index] = valid_nominal_owner?(owner_index)
    end

    private def valid_nominal_owner?(owner_index : Int32) : Bool
      return false unless keyword_inventory_complete?
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef)

      children = owner.children.map { |ref| @nodes[ref.index.to_i32] }
      return false unless children.size >= 2 && children.last.kind.nominal_body?
      body = children.last
      header = children[0...-1]
      return false unless valid_header_roles?(owner, header)

      end_span = owner.end_span
      return false unless end_span && owner.span.end_byte == end_span.end_byte &&
                          keyword_span?("end", end_span.start_byte, end_span.end_byte)

      opener_keyword = if owner.kind.module_def?
                         "module"
                       elsif owner.is_struct
                         return false if owner.is_abstract
                         "struct"
                       else
                         "class"
                       end
      opener_start = owner.span.start_byte
      header_start = opener_start
      if owner.kind.class_def? && owner.is_abstract
        return false unless keyword_span?("abstract", opener_start, opener_start + "abstract".bytesize)
        class_start = @layout.skip_complete_syntax_trivia(opener_start + "abstract".bytesize, owner.span.end_byte)
        return false unless class_start && keyword_span?("class", class_start, class_start + "class".bytesize)
        header_start = class_start
      end
      return false unless keyword_span?(opener_keyword, header_start, header_start + opener_keyword.bytesize)

      cursor = header_start + opener_keyword.bytesize.to_i64
      return false unless complete_trivia_to?(cursor, header.first.span.start_byte)
      header.each_with_index do |child, index|
        next_child = header[index + 1]?
        break unless next_child
        gap_start = child.span.end_byte
        if superclass_child?(owner, header, index + 1)
          return false unless complete_less_than_gap?(gap_start, next_child.span.start_byte)
        else
          return false unless complete_trivia_to?(gap_start, next_child.span.start_byte)
        end
      end

      body_children = body.children.map { |ref| @nodes[ref.index.to_i32] }
      first_body_start = body_children.first?.try(&.span.start_byte) || end_span.start_byte
      if body_children.empty?
        return false unless complete_trivia_to?(header.last.span.end_byte, first_body_start, controls: true)
      else
        return false unless complete_declaration_separators_to?(header.last.span.end_byte, first_body_start)
      end
      tail_start = if body_children.empty?
                     first_body_start
                   else
                     return false unless body.span.start_byte == body_children.first.span.start_byte &&
                                         body.span.end_byte == body_children.last.span.end_byte
                     body_children.each_cons_pair do |left, right|
                       return false unless complete_declaration_separators_to?(left.span.end_byte, right.span.start_byte)
                     end
                     body_children.last.span.end_byte
                   end
      return false unless complete_trivia_to?(tail_start, end_span.start_byte, controls: true)
      body_children.empty? ? body.span.start_byte == end_span.start_byte : true
    end

    private def valid_header_roles?(owner : SyntaxNode, header : Array(SyntaxNode)) : Bool
      return false unless header.first?.try(&.kind.path?)
      if owner.kind.module_def?
        header.size == 1 || (header.size == 2 && header[1].kind.type_parameter_list?)
      else
        case header.size
        when 1
          true
        when 2
          header[1].kind.type_parameter_list? || header[1].kind.path?
        when 3
          header[1].kind.type_parameter_list? && header[2].kind.path?
        else
          false
        end
      end
    end

    private def superclass_child?(owner : SyntaxNode, header : Array(SyntaxNode), child_index : Int32) : Bool
      owner.kind.class_def? && child_index == header.size - 1 &&
        header[child_index].kind.path? && child_index > 0
    end

    private def complete_less_than_gap?(start : Int64, finish : Int64) : Bool
      operator = @layout.skip_complete_syntax_trivia(start, finish)
      !!(operator && operator < finish && @revision.byte_at(operator) == '<'.ord.to_u8 &&
        @layout.skip_complete_syntax_trivia(operator + 1, finish) == finish)
    end

    private def complete_trivia_to?(start : Int64, finish : Int64, controls : Bool = false) : Bool
      if controls
        @layout.skip_complete_control_separators(start, finish) == finish
      else
        @layout.skip_complete_syntax_trivia(start, finish) == finish
      end
    end

    private def complete_declaration_separators_to?(start : Int64, finish : Int64) : Bool
      return false unless complete_trivia_to?(start, finish, controls: true)

      cursor = start
      has_separator = false
      while cursor < finish
        byte = @revision.byte_at(cursor)
        case byte
        when 0x20_u8, 0x09_u8
          cursor += 1
        when 0x0a_u8
          has_separator = true
          cursor += 1
        when 0x0d_u8
          return false if cursor + 1 >= finish || @revision.byte_at(cursor + 1) != 0x0a_u8
          has_separator = true
          cursor += 2
        when ';'.ord.to_u8
          has_separator = true
          cursor += 1
        when '#'.ord.to_u8
          cursor += 1
          while cursor < finish && @revision.byte_at(cursor) != 0x0a_u8
            cursor += 1
          end
        else
          return false
        end
      end
      has_separator
    end

    private def keyword_span?(keyword : String, start : Int64, finish : Int64) : Bool
      keyword_ranges[keyword].includes?({start, finish})
    end

    private def keyword_inventory_complete? : Bool
      complete = @keyword_inventory_complete
      return complete.not_nil! unless complete.nil?

      ranges_by_keyword = {} of String => Set(Tuple(Int64, Int64))
      complete = true
      KEYWORDS.each do |keyword|
        ranges = Set(Tuple(Int64, Int64)).new
        if spans = @source_index.keyword_spans(keyword)
          spans.each { |span| ranges << {span.start_byte, span.end_byte} }
        else
          complete = false
        end
        ranges_by_keyword[keyword] = ranges
      end
      @keyword_ranges = ranges_by_keyword
      @keyword_inventory_complete = complete
      complete
    end

    private def keyword_ranges : Hash(String, Set(Tuple(Int64, Int64)))
      @keyword_ranges || begin
        keyword_inventory_complete?
        @keyword_ranges.not_nil!
      end
    end
  end
end
