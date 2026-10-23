require "set"

module AdamasV2
  # Authenticates Include as one direct nominal member with a source-owned
  # keyword, Path/GenericType target, and complete declaration owner corridor.
  private class IncludeOwnershipValidator
    @layout : SyntaxSourceLayout
    @include_keyword_ranges : Set(Tuple(Int64, Int64))?
    @include_keyword_inventory_complete : Bool?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
      @nominal_body_source_owner_fact : NominalBodySourceOwnerFact,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @include_keyword_ranges = nil
      @include_keyword_inventory_complete = nil
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless node.kind.include?

        unless valid_include_member?(index.to_i32, parent_index)
          raise ArgumentError.new("Include owner rejected the source or declaration corridor")
        end
      end
    end

    private def valid_include_member?(include_index : Int32, parent_index : Array(Int32)) : Bool
      return false unless include_keyword_inventory_complete?
      include_node = @nodes[include_index]?
      return false unless include_node && include_node.kind.include? && include_node.children.size == 1
      return false unless include_node.name.nil? && include_node.value.nil? && include_node.integer_literal.nil? &&
                          include_node.call_form.nil? && include_node.name_span.nil? &&
                          !include_node.path_is_absolute && !include_node.is_struct && !include_node.is_abstract &&
                          include_node.visibility.nil? && include_node.end_span.nil?

      target = @nodes[include_node.children.first.index.to_i32]?
      return false unless target && target.kind.in?(SyntaxNodeKind::Path, SyntaxNodeKind::GenericType) &&
                          include_node.span.end_byte == target.span.end_byte
      keyword_end = include_node.span.start_byte + "include".bytesize
      return false unless include_node.span.start_byte <= target.span.start_byte &&
                          include_keyword_ranges.includes?({include_node.span.start_byte, keyword_end}) &&
                          @layout.skip_horizontal_only(keyword_end, target.span.start_byte) == target.span.start_byte

      body_index = parent_index[include_index]?
      return false unless body_index && body_index >= 0
      body = @nodes[body_index]?
      return false unless body && body.kind.nominal_body?

      owner_index = parent_index[body_index]?
      return false unless owner_index && owner_index >= 0
      owner = @nodes[owner_index]?
      return false unless owner && owner.kind.in?(SyntaxNodeKind::ClassDef, SyntaxNodeKind::ModuleDef) &&
                          owner.children.last? == body.ref

      @nominal_body_source_owner_fact.valid_owner?(owner_index.to_i32)
    end

    private def include_keyword_inventory_complete? : Bool
      cached = @include_keyword_inventory_complete
      return cached.not_nil! unless cached.nil?

      ranges = Set(Tuple(Int64, Int64)).new
      inventory_complete = false
      if spans = @source_index.keyword_spans("include")
        spans.each { |span| ranges << {span.start_byte, span.end_byte} }
        inventory_complete = true
      end
      @include_keyword_ranges = ranges
      @include_keyword_inventory_complete = inventory_complete
      inventory_complete
    end

    private def include_keyword_ranges : Set(Tuple(Int64, Int64))
      @include_keyword_ranges || begin
        include_keyword_inventory_complete?
        @include_keyword_ranges.not_nil!
      end
    end
  end
end
