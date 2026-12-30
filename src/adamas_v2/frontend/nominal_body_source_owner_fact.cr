require "set"

module AdamasV2
  # Reusable source proof for a nominal owner and its complete body corridor.
  # This authenticates the declaration context; individual member validators
  # still prove their own member spelling and slot geometry.
  private class NominalBodySourceOwnerFact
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
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @layout = SyntaxSourceLayout.new(@revision, @nodes, language_profile: @language_profile)
      @keyword_ranges = nil
      @keyword_inventory_complete = nil
      @nominal_owner_cache = nil
    end

    def valid_owner?(owner_index : Int32) : Bool
      valid_nominal_owner_cached?(owner_index)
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
      opener_start = if owner.is_struct
                       @layout.export_declaration_keyword_start(owner.span.start_byte, owner.span.end_byte, "struct") || owner.span.start_byte
                     else
                       owner.span.start_byte
                     end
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
