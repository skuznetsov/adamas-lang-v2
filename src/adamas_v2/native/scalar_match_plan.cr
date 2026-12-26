require "./declared_failure_domain"
require "./scalar_ir"
require "set"

module AdamasV2
  # Match diagnostics retain the source location of the rejected pattern.
  class ScalarMatchError < ArgumentError
    getter span : SourceSpan

    def initialize(@span : SourceSpan, message : String)
      super(message)
    end
  end

  # A source-owned, ordered dispatch plan. Empty key lists designate either
  # the success arm or the final else arm, identified by their respective
  # indices. Keys are decimal LLVM constants.
  class ScalarMatchPlan
    getter tree : SyntaxTree
    getter node : SyntaxNode
    getter type : ScalarValueType
    getter domain : DeclaredFailureDomain?
    getter fallback_index : Int32?
    getter success_index : Int32?
    getter binding_slot : Int32?

    @keys : Array(Array(String))
    @arms : Array(NodeRef)
    @binding_name : String?
    @fallible : Bool

    private def initialize(
      @tree : SyntaxTree,
      @node : SyntaxNode,
      @type : ScalarValueType,
      @domain : DeclaredFailureDomain?,
      keys : Array(Array(String)),
      arms : Array(NodeRef),
      @fallback_index : Int32?,
      @success_index : Int32?,
      @binding_slot : Int32?,
      binding_name : String?,
      @fallible : Bool,
    )
      @keys = keys.map { |list| list.map { |key| String.new(key.to_slice) } }
      @arms = arms.dup
      @binding_name = binding_name.try { |name| String.new(name.to_slice) }
    end

    def self.local_name(slot : Int32) : String
      "$match:#{slot}"
    end

    def arm_count : Int32
      @arms.size
    end

    def result_type(children : Array(NodeRef), &type_of : NodeRef -> ScalarValueType?) : ScalarValueType
      result : ScalarValueType? = nil
      children.last(arm_count).each do |ref|
        next unless type = yield ref
        if type.no_value? || type.call_scoped_handle? || type.int32_or_bool?
          raise ScalarMatchError.new(@node.span, "native match arms must produce scalar values")
        end
        if result && result != type
          raise ScalarMatchError.new(@node.span, "native match arms must have the same type")
        end
        result = type
      end
      result || ScalarValueType::NoValue
    end

    def keys : Array(Array(String))
      @keys.map { |list| list.map { |key| String.new(key.to_slice) } }
    end

    def arms : Array(NodeRef)
      @arms.dup
    end

    def binding_name : String?
      @binding_name.try { |name| String.new(name.to_slice) }
    end

    def fallible? : Bool
      @fallible
    end

    def self.capture(
      tree : SyntaxTree,
      node : SyntaxNode,
      type : ScalarValueType,
      domain : DeclaredFailureDomain? = nil,
      *,
      fallible : Bool = false,
      binding_slot : Int32? = nil,
    ) : self
      # Do not trust virtual accessors on a subclass or a node from a
      # different arena. The diagnostic is always anchored in this tree.
      unless tree.class == SyntaxTree
        raise ArgumentError.new("native match requires an exact syntax tree")
      end
      root_span = tree.resolve(tree.root).span
      unless node.class == SyntaxNode && owned_node?(tree, node)
        raise ScalarMatchError.new(root_span, "native match requires an authenticated experimental Adamas match")
      end
      unless tree.language_profile.experimental_adamas? && node.kind.case? && node.value == "match"
        raise ScalarMatchError.new(node.span, "native match requires an authenticated experimental Adamas match")
      end

      if domain
        unless domain.class == DeclaredFailureDomain && domain.bound_to?(tree)
          raise ScalarMatchError.new(node.span, "native match domain belongs to a different syntax tree")
        end
      end
      if fallible
        unless domain
          raise ScalarMatchError.new(node.span, "native fallible match requires a declared error domain")
        end
      elsif type.enum_value?
        unless domain && domain.type_names.size == 1
          raise ScalarMatchError.new(node.span, "native enum match requires one declared enum domain")
        end
      elsif domain
        raise ScalarMatchError.new(node.span, "native match cannot attach a domain to a scalar subject")
      end
      unless type.bool? || type.int32? || type.u_int32? || type.u_int64? || type.enum_value? ||
             (fallible && (type.byte_unit? || type.frame_status?))
        raise ScalarMatchError.new(node.span, "native match requires a supported scalar subject")
      end

      keys = [] of Array(String)
      arms = [] of NodeRef
      fallback_index : Int32? = nil
      success_index : Int32? = nil
      success_name : String? = nil
      success_slot : Int32? = nil
      seen = Set(String).new
      children = node.children
      if children.size < 2
        raise ScalarMatchError.new(node.span, "native match requires at least one when arm")
      end

      children[1..].each_with_index do |arm_ref, index|
        arm = tree.resolve(arm_ref)
        if arm.kind.else_arm?
          unless index == children.size - 2 && fallback_index.nil?
            raise ScalarMatchError.new(arm.span, "native match requires ordered when and else arms")
          end
          fallback_index = index
          keys << [] of String
          arms << body_ref!(tree, arm)
          next
        end
        unless arm.kind.when_arm? && arm.children.size == 2 && fallback_index.nil?
          raise ScalarMatchError.new(arm.span, "native match requires ordered when and else arms")
        end
        header = tree.resolve(arm.children[0])
        body = tree.resolve(arm.children[1])
        unless header.kind.when_header? && !header.children.empty? && body.kind.when_body?
          raise ScalarMatchError.new(arm.span, "native match requires ordered when and else arms")
        end
        arms << body_ref!(tree, body)
        patterns = header.children.map { |ref| tree.resolve(ref) }
        if fallible && patterns.any? { |pattern| ok_pattern?(pattern) }
          unless patterns.size == 1
            raise ScalarMatchError.new(header.span, "native match ok arm must be separate")
          end
          pattern = patterns.first
          if success_index
            raise ScalarMatchError.new(pattern.span, "duplicate native match ok arm")
          end
          name = ok_binding!(tree, pattern)
          if name
            slot = binding_slot
            unless slot && slot >= 0
              raise ScalarMatchError.new(pattern.span, "native match ok binding requires a local slot")
            end
            success_name = name
            success_slot = slot
          end
          success_index = index
          keys << [] of String
          next
        end

        arm_keys = [] of String
        patterns.each do |pattern|
          key, display = if fallible || type.enum_value?
                           enum_key!(tree, pattern, domain.not_nil!)
                         else
                           literal_key!(pattern, type)
                         end
          unless seen.add?(key)
            raise ScalarMatchError.new(pattern.span, "duplicate native match pattern #{display}")
          end
          arm_keys << key
        end
        keys << arm_keys
      end

      if fallible && success_index.nil?
        raise ScalarMatchError.new(node.span, "native fallible match requires exactly one ok arm")
      end

      # Integer subjects are open even when the authored keys happen to span
      # a small range. Boolean and declared enum subjects have a finite set.
      missing = if fallible || type.enum_value?
                  domain.not_nil!.variants.reject { |_, tag| seen.includes?(tag.to_s) }.keys
                elsif type.bool?
                  ["false", "true"].reject { |name| seen.includes?(name == "true" ? "1" : "0") }
                else
                  nil
                end
      if fallback_index
        if missing && missing.empty?
          fallback = tree.resolve(children[fallback_index + 1])
          raise ScalarMatchError.new(fallback.span, "native match else arm is unreachable")
        end
      elsif missing
        unless missing.empty?
          raise ScalarMatchError.new(node.span, "non-exhaustive native match, missing #{missing.join(", ")}")
        end
      else
        raise ScalarMatchError.new(node.span, "native match requires an else arm for #{type}")
      end

      new(tree, node, type, domain, keys, arms, fallback_index, success_index, success_slot, success_name, fallible)
    end

    private def self.owned_node?(tree : SyntaxTree, node : SyntaxNode) : Bool
      tree.resolve(node.ref).same?(node)
    rescue ArgumentError | IndexError
      false
    end

    private def self.body_ref!(tree : SyntaxTree, body : SyntaxNode) : NodeRef
      children = body.children
      if children.empty?
        raise ScalarMatchError.new(body.span, "native match arm requires a nonempty body")
      end
      children.size == 1 ? children.first : body.ref
    end

    private def self.ok_pattern?(node : SyntaxNode) : Bool
      (node.kind.call? || node.kind.var?) && node.name == "ok"
    end

    private def self.ok_binding!(tree : SyntaxTree, pattern : SyntaxNode) : String?
      if pattern.children.empty? &&
         (pattern.kind.var? || (pattern.kind.call? && pattern.call_form.try(&.implicit?))) &&
         source_text(tree, pattern) == "ok"
        return nil
      end
      unless pattern.kind.call? && pattern.call_form.try(&.parenthesized_direct?) && pattern.children.size == 1
        raise ScalarMatchError.new(pattern.span, "native match requires a bare ok binding name")
      end
      argument = tree.resolve(pattern.children.first)
      name = argument.name
      bare = argument.kind.var? || (argument.kind.call? && argument.call_form.try(&.implicit?))
      unless bare && argument.children.empty? && name && name != "self" && name != "_" &&
             name.matches?(/\A[a-z_][a-zA-Z0-9_]*\z/) && source_text(tree, argument) == name
        raise ScalarMatchError.new(argument.span, "native match requires a bare ok binding name")
      end
      name
    end

    private def self.source_text(tree : SyntaxTree, node : SyntaxNode) : String
      span = node.span
      String.new(tree.revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
    end

    private def self.enum_key!(
      tree : SyntaxTree,
      pattern : SyntaxNode,
      domain : DeclaredFailureDomain,
    ) : Tuple(String, String)
      tag = domain.tag(tree, pattern)
      unless tag
        raise ScalarMatchError.new(pattern.span, "native match pattern must be a variant of #{domain.describe}")
      end
      {tag.to_s, source_text(tree, pattern)}
    end

    private def self.literal_key!(pattern : SyntaxNode, type : ScalarValueType) : Tuple(String, String)
      if type.bool? && pattern.kind.bool_literal?
        case pattern.value
        when "true"  then return {"1", "true"}
        when "false" then return {"0", "false"}
        end
      elsif pattern.kind.number_literal? && (literal = pattern.integer_literal)
        if type.int32? && (value = literal.int32_value)
          return {value.to_s, value.to_s}
        elsif type.u_int32? && literal.kind.in?(IntegerLiteralKind::DecimalUInt32, IntegerLiteralKind::HexUInt32) &&
              literal.raw_spelling.ends_with?("_u32")
          value = literal.value
          if value.is_a?(UInt64) && value <= UInt32::MAX
            return {value.to_s, value.to_s}
          end
        elsif type.u_int64? && literal.kind.in?(IntegerLiteralKind::DecimalUInt64, IntegerLiteralKind::HexUInt64) &&
              literal.raw_spelling.ends_with?("_u64")
          value = literal.value
          return {value.to_s, value.to_s} if value.is_a?(UInt64)
        end
      end
      raise ScalarMatchError.new(pattern.span, "native match pattern must be #{type.int32? ? "an" : "a"} #{type} literal")
    end
  end
end
