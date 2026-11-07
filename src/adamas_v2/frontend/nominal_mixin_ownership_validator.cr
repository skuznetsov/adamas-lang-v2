require "set"

module AdamasV2
  # Authenticates Include and Extend as direct nominal members with a
  # source-owned keyword, target, and complete declaration owner corridor.
  private class NominalMixinOwnershipValidator
    KEYWORDS = {"include", "extend"}

    @layout : SyntaxSourceLayout
    @keyword_ranges : Hash(String, Set(Tuple(Int64, Int64)))?
    @keyword_inventory_complete : Bool?

    def initialize(
      @revision : SourceRevision,
      @nodes : Array(SyntaxNode),
      @source_index : NamedCallArgumentsSourceIndex,
      @nominal_body_source_owner_fact : NominalBodySourceOwnerFact,
      @authorized_lib_include_refs : Set(NodeRef) = Set(NodeRef).new,
    )
      @layout = SyntaxSourceLayout.new(@revision)
      @keyword_ranges = nil
      @keyword_inventory_complete = nil
    end

    def validate_ownership!(parent_index : Array(Int32)) : Nil
      @nodes.each_with_index do |node, index|
        next unless nominal_mixin?(node.kind)
        next if node.kind.include? && @authorized_lib_include_refs.includes?(node.ref)

        unless valid_mixin_member?(index.to_i32, parent_index)
          raise ArgumentError.new("#{node.kind} owner rejected the source or declaration corridor")
        end
      end
    end

    private def valid_mixin_member?(mixin_index : Int32, parent_index : Array(Int32)) : Bool
      return false unless keyword_inventory_complete?
      mixin_node = @nodes[mixin_index]?
      return false unless mixin_node && nominal_mixin?(mixin_node.kind) && mixin_node.children.size == 1
      return false unless mixin_node.name.nil? && mixin_node.value.nil? && mixin_node.integer_literal.nil? &&
                          mixin_node.call_form.nil? && mixin_node.name_span.nil? &&
                          !mixin_node.path_is_absolute && !mixin_node.is_struct && !mixin_node.is_abstract &&
                          mixin_node.visibility.nil? && mixin_node.end_span.nil?

      keyword = mixin_keyword(mixin_node.kind)
      return false unless keyword && keyword_ranges[keyword].includes?({mixin_node.span.start_byte, mixin_node.span.start_byte + keyword.bytesize})

      target = @nodes[mixin_node.children.first.index.to_i32]?
      return false unless target && valid_target?(target) && mixin_node.span.end_byte == target.span.end_byte
      return false unless mixin_node.span.start_byte <= target.span.start_byte &&
                          @layout.skip_complete_syntax_trivia(mixin_node.span.start_byte + keyword.bytesize, target.span.start_byte) == target.span.start_byte

      body_index = parent_index[mixin_index]?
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

    private def valid_target?(target : SyntaxNode) : Bool
      case target.kind
      when .path?, .generic_type?
        true
      when .var?
        target.name == "self" && target.children.empty? && @layout.span_matches?(target.span, "self")
      else
        false
      end
    end

    private def nominal_mixin?(kind : SyntaxNodeKind) : Bool
      kind.include? || kind.extend?
    end

    private def mixin_keyword(kind : SyntaxNodeKind) : String?
      return "include" if kind.include?
      return "extend" if kind.extend?
      nil
    end

    private def keyword_inventory_complete? : Bool
      cached = @keyword_inventory_complete
      return cached.not_nil! unless cached.nil?

      ranges = {} of String => Set(Tuple(Int64, Int64))
      complete = true
      KEYWORDS.each do |keyword|
        spans = @source_index.keyword_spans(keyword)
        unless spans
          complete = false
          next
        end
        keyword_ranges = Set(Tuple(Int64, Int64)).new
        spans.each { |span| keyword_ranges << {span.start_byte, span.end_byte} }
        ranges[keyword] = keyword_ranges
      end
      @keyword_ranges = ranges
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
