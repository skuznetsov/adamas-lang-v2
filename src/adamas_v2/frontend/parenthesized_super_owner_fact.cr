require "set"

module AdamasV2
  # Parser publication translates a failed source-ownership check into
  # Unsupported. Direct SyntaxTree validation callers continue to observe an
  # ArgumentError.
  private class ParenthesizedSuperOwnershipError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan)
      super("super Call requires an exact source-owned name and declaration boundaries")
    end
  end

  # Confirms the authored `super` token and any declaration owners actually
  # present in its parent chain. Call spelling, arguments, and parent links are
  # otherwise authenticated by the shared expression and tree validators.
  private class ParenthesizedSuperOwnerFact
    KEYWORDS = {"def", "end"}

    @layout : SyntaxSourceLayout
    @keyword_ranges : Hash(String, Set(Tuple(Int64, Int64)))
    @keyword_inventory_complete : Bool

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
      @nominal_body_source_owner_fact : NominalBodySourceOwnerFact,
    )
      @layout = SyntaxSourceLayout.new(@revision, @nodes)
      @keyword_ranges = {} of String => Set(Tuple(Int64, Int64))
      @keyword_inventory_complete = @source_index.complete?
      KEYWORDS.each do |keyword|
        ranges = Set(Tuple(Int64, Int64)).new
        if spans = @source_index.keyword_spans(keyword)
          spans.each { |span| ranges << {span.start_byte, span.end_byte} }
        else
          @keyword_inventory_complete = false
        end
        @keyword_ranges[keyword] = ranges
      end
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless direct_super_call?(node)
        unless valid_super_source?(node) && valid_ancestor_sources?(index.to_i32, parent_index)
          raise ParenthesizedSuperOwnershipError.new(node.span)
        end
      end
    end

    private def direct_super_call?(node : SyntaxNode) : Bool
      node.kind.call? && node.name == "super" && node.receiver_argument_children.nil?
    end

    private def valid_super_source?(call : SyntaxNode) : Bool
      name_span = call.name_span || return false
      call.span.start_byte == name_span.start_byte &&
        name_span.end_byte <= call.span.end_byte &&
        @layout.identifier_token_at?(name_span.start_byte, name_span.end_byte, "super")
    end

    private def valid_ancestor_sources?(call_index : Int32, parent_index : Array(Int32)) : Bool
      return false unless parent_index.size == @nodes.size

      ancestor_index = parent_index[call_index]?
      while ancestor_index && ancestor_index >= 0
        ancestor = @nodes[ancestor_index]?
        return false unless ancestor

        if ancestor.kind.method_def?
          return false unless valid_method_definition_tokens?(ancestor)
        elsif ancestor.kind.function_def?
          return false unless valid_function_definition_tokens?(ancestor)
        elsif ancestor.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef)
          return false unless @nominal_body_source_owner_fact.valid_owner?(ancestor_index)
        end

        ancestor_index = parent_index[ancestor_index]?
      end
      true
    end

    private def valid_method_definition_tokens?(method : SyntaxNode) : Bool
      return false unless @keyword_inventory_complete
      ending = method.end_span || return false
      method.span.start_byte < method.span.end_byte &&
        method.span.end_byte == ending.end_byte && ending.end_byte - ending.start_byte == 3 &&
        keyword_at?("def", method.span.start_byte, method.span.start_byte + 3) &&
        keyword_at?("end", ending.start_byte, ending.end_byte)
    end

    private def valid_function_definition_tokens?(function : SyntaxNode) : Bool
      return false unless @keyword_inventory_complete && function.end_span.nil?
      ending_start = function.span.end_byte - 3
      ending_start >= function.span.start_byte &&
        keyword_at?("def", function.span.start_byte, function.span.start_byte + 3) &&
        keyword_at?("end", ending_start, function.span.end_byte)
    end

    private def keyword_at?(spelling : String, start_byte : Int64, end_byte : Int64) : Bool
      ranges = @keyword_ranges[spelling]?
      ranges ? ranges.includes?({start_byte, end_byte}) : false
    end
  end
end
