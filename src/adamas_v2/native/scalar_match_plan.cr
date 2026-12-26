require "./declared_failure_domain"
require "./scalar_ir"
require "./scalar_match_patterns"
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
    getter guard_count : Int32

    @keys : Array(Array(String))
    @arms : Array(NodeRef)
    @binding_name : String?
    @fallible : Bool
    @guards : Array(NodeRef?)
    @success_indices : Array(Int32)
    @bindings : Array(Array(ScalarMatchBinding))
    @tests : Array(Array(ScalarMatchTest))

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
      guards : Array(NodeRef?),
      success_indices : Array(Int32),
      bindings : Array(Array(ScalarMatchBinding)),
      tests : Array(Array(ScalarMatchTest)),
    )
      @keys = keys.map { |list| list.map { |key| String.new(key.to_slice) } }
      @arms = arms.dup
      @binding_name = binding_name.try { |name| String.new(name.to_slice) }
      @guards = guards.dup
      @guard_count = guards.count { |guard| !guard.nil? }
      @success_indices = success_indices.dup
      @bindings = bindings.map(&.dup)
      @tests = tests.map(&.dup)
    end

    def self.local_name(slot : Int32) : String
      "$match:#{slot}"
    end

    def arm_count : Int32
      @arms.size
    end

    def tail_count : Int32
      arm_count + @guard_count
    end

    def guards : Array(NodeRef?)
      @guards.dup
    end

    def success_indices : Array(Int32)
      @success_indices.dup
    end

    def bindings : Array(Array(ScalarMatchBinding))
      @bindings.map(&.dup)
    end

    def tests : Array(Array(ScalarMatchTest))
      @tests.map(&.dup)
    end

    # Scalar IR children retain source order, including guards immediately
    # before their respective bodies.
    def arm_refs(children : Array(NodeRef)) : Array(NodeRef)
      tail_refs(children).map { |pair| pair[1] }
    end

    def guard_refs(children : Array(NodeRef)) : Array(NodeRef?)
      tail_refs(children).map { |pair| pair[0] }
    end

    private def tail_refs(children : Array(NodeRef)) : Array(Tuple(NodeRef?, NodeRef))
      raise ArgumentError.new("native match lost its arms") if children.size < tail_count
      index = children.size - tail_count
      @guards.map do |guard|
        guard_ref = guard ? children[index] : nil
        index += 1 if guard
        body = children[index]
        index += 1
        {guard_ref, body}
      end
    end

    def result_type(children : Array(NodeRef), &type_of : NodeRef -> ScalarValueType?) : ScalarValueType
      result : ScalarValueType? = nil
      arm_refs(children).each do |ref|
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
      success_domain : DeclaredFailureDomain? = nil,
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

      if fallible && type.enum_value? && !success_domain
        raise ScalarMatchError.new(node.span, "native enum success requires one declared enum domain")
      end
      if success_domain && (!fallible || !type.enum_value? || success_domain.class != DeclaredFailureDomain || !success_domain.bound_to?(tree) || success_domain.type_names.size != 1)
        raise ScalarMatchError.new(node.span, "native match has an incompatible success domain")
      end

      keys = [] of Array(String)
      arms = [] of NodeRef
      guards = [] of NodeRef?
      bindings = [] of Array(ScalarMatchBinding)
      tests = [] of Array(ScalarMatchTest)
      success_indices = [] of Int32
      fallback_index : Int32? = nil
      success_name : String? = nil
      next_slot = binding_slot
      # Every root pattern has one explicit discriminator. Check only rows
      # with that discriminator so distinct integer and unit arms stay linear.
      rows = Hash(String, Array(Array(ScalarPattern))).new { |hash, key| hash[key] = [] of Array(ScalarPattern) }
      success_rows = [] of Array(ScalarPattern)
      coverage = ScalarPatternCoverage.new(domain || success_domain)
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
          guards << nil
          bindings << [] of ScalarMatchBinding
          tests << [] of ScalarMatchTest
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
        guard = header.value == "guard" ? patterns.pop : nil
        guards << guard.try(&.ref)
        arm_bindings = [] of ScalarMatchBinding
        arm_tests = [] of ScalarMatchTest
        arm_keys = [] of String
        used_names = Set(String).new
        if fallible && patterns.any? { |pattern| ok_pattern?(pattern) }
          unless patterns.size == 1
            raise ScalarMatchError.new(header.span, "native match ok arm must be separate")
          end
          pattern = patterns.first
          success_wildcard = wildcard(type, success_domain.try(&.type_names) || [] of String)
          unless coverage.useful?(success_rows, [success_wildcard], pattern.span)
            raise ScalarMatchError.new(pattern.span, "duplicate native match ok arm")
          end
          argument = ok_argument!(tree, pattern)
          pointer = [next_slot] of Int32?
          success_pattern = if argument
                              parse_pattern!(tree, argument, type, success_domain, success_domain.try(&.type_names) || [] of String,
                                0, true, true, arm_bindings, arm_tests, used_names, pointer)
                            else
                              wildcard(type, success_domain.try(&.type_names) || [] of String)
                            end
          next_slot = pointer[0]
          unless coverage.useful?(success_rows, [success_pattern], pattern.span)
            raise ScalarMatchError.new(pattern.span, "duplicate native match ok arm")
          end
          success_rows << [success_pattern] unless guard
          success_indices << index
          success_name ||= arm_bindings.first?.try(&.name) if arm_bindings.first?.try(&.offset) == 0
        else
          alternatives = Set(String).new
          patterns.each do |pattern|
            pointer = [next_slot] of Int32?
            parsed = parse_pattern!(tree, pattern, fallible ? ScalarValueType::EnumValue : type, domain,
              domain.try(&.type_names) || [] of String, 0, false, false, arm_bindings, arm_tests, used_names, pointer)
            next_slot = pointer[0]
            key = parsed.key.not_nil!
            unless alternatives.add?(key) && coverage.useful?(rows[key], [parsed], pattern.span)
              display = if parsed.type.enum_value?
                          source_text(tree, pattern)
                        elsif parsed.key
                          literal_key!(pattern, parsed.type)[1]
                        else
                          source_text(tree, pattern)
                        end
              raise ScalarMatchError.new(pattern.span, "duplicate native match pattern #{display}")
            end
            if patterns.size > 1 && (!arm_bindings.empty? || !arm_tests.empty?)
              raise ScalarMatchError.new(header.span, "native match alternatives cannot bind or test payload fields")
            end
            rows[key] << [parsed] unless guard
            arm_keys << key
          end
        end
        bindings << arm_bindings
        tests << arm_tests
        keys << arm_keys
      end

      if fallible && success_indices.empty?
        raise ScalarMatchError.new(node.span, "native fallible match requires an ok arm")
      end

      # A guard can fail. Only unguarded rows establish coverage.
      missing = if fallible || type.enum_value?
                  domain.not_nil!.variants.compact_map do |path, tag|
                    constructor = constructor_for(domain.not_nil!, path, tag, ScalarValueType::EnumValue, domain.not_nil!.type_names)
                    path if coverage.useful?(rows[tag.to_s], [constructor], node.span)
                  end
                elsif type.bool?
                  ["false", "true"].compact_map do |name|
                    key = name == "true" ? "1" : "0"
                    candidate = ScalarPattern.new(type, [] of String, key, [] of ScalarPattern)
                    name if coverage.useful?(rows[key], [candidate], node.span)
                  end
                else
                  nil
                end
      missing_success = fallible && coverage.useful?(success_rows, [wildcard(type, success_domain.try(&.type_names) || [] of String)], node.span)
      if missing_success
        raise ScalarMatchError.new(node.span, "non-exhaustive native match, missing ok")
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

      used_slot = bindings.any? { |arm_bindings| !arm_bindings.empty? } ? binding_slot : nil
      new(tree, node, type, domain, keys, arms, fallback_index, success_indices.first?, used_slot,
        success_name, fallible, guards, success_indices, bindings, tests)
    end

    private def self.wildcard(type : ScalarValueType, names : Array(String)) : ScalarPattern
      ScalarPattern.new(type, names, nil, [] of ScalarPattern)
    end

    private def self.constructor_for(domain : DeclaredFailureDomain, path : String, tag : Int32,
                                     type : ScalarValueType, names : Array(String)) : ScalarPattern
      children = domain.fields_for(path).map do |field|
        wildcard(field.type, field.enum_name.try { |n| [n] } || [] of String)
      end
      ScalarPattern.new(type, names, tag.to_s, children)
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

    private def self.ok_argument!(tree : SyntaxTree, pattern : SyntaxNode) : SyntaxNode?
      if pattern.children.empty? &&
         (pattern.kind.var? || (pattern.kind.call? && pattern.call_form.try(&.implicit?))) &&
         source_text(tree, pattern) == "ok"
        return nil
      end
      unless pattern.kind.call? && pattern.call_form.try(&.parenthesized_direct?) && pattern.children.size == 1
        raise ScalarMatchError.new(pattern.span, "native match expects ok, ok(name) or an ok variant pattern")
      end
      argument = tree.resolve(pattern.children.first)
      unless bare_name?(tree, argument) || argument.kind.wildcard_pattern? ||
             argument.kind.variant_application? || argument.kind.path?
        raise ScalarMatchError.new(argument.span, "native match expects ok, ok(name) or an ok variant pattern")
      end
      argument
    end

    private def self.bare_name?(tree : SyntaxTree, node : SyntaxNode) : Bool
      name = node.name
      bare = node.kind.var? || (node.kind.call? && node.call_form.try(&.implicit?))
      !!(bare && node.children.empty? && name && name != "self" && name != "_" &&
        name.matches?(/\A[a-z_][a-zA-Z0-9_]*\z/) && source_text(tree, node) == name)
    end

    # Root dispatch compares the first key separately. Nested discriminators
    # and literals become ordered tests at offsets in the flattened payload.
    private def self.parse_pattern!(
      tree : SyntaxTree,
      pattern : SyntaxNode,
      type : ScalarValueType,
      domain : DeclaredFailureDomain?,
      names : Array(String),
      offset : Int32,
      allow_binding : Bool,
      emit_test : Bool,
      bindings : Array(ScalarMatchBinding),
      tests : Array(ScalarMatchTest),
      used_names : Set(String),
      next_slot : Array(Int32?),
    ) : ScalarPattern
      if allow_binding && pattern.kind.wildcard_pattern?
        return wildcard(type, names)
      end
      if allow_binding && bare_name?(tree, pattern)
        name = pattern.name.not_nil!
        unless used_names.add?(name)
          raise ScalarMatchError.new(pattern.span, "duplicate native match binding #{name}")
        end
        slot = next_slot[0]
        unless slot && slot >= 0
          message = offset == 0 ? "native match ok binding requires a local slot" : "native match binding requires a local slot"
          raise ScalarMatchError.new(pattern.span, message)
        end
        enum_name = names.first? if type.enum_value?
        width = if type.enum_value?
                  enum_domain = domain.try(&.nested_domain(enum_name.not_nil!))
                  raise ScalarMatchError.new(pattern.span, "native match requires a declared enum binding") unless enum_domain
                  1 + enum_domain.payload_words
                else
                  1
                end
        bindings << ScalarMatchBinding.new(name, slot, type, offset, width, enum_name)
        next_slot[0] = slot + 1
        return wildcard(type, names)
      end

      if type.enum_value?
        path = pattern.kind.variant_application? ? tree.resolve(pattern.children.first) : pattern
        args = pattern.kind.variant_application? ? pattern.children[1..].map { |ref| tree.resolve(ref) } : [] of SyntaxNode
        owner = if path.kind.path? && !path.path_is_absolute && path.children.size == 2
                  tree.resolve(path.children.first).name
                end
        owned_domain = owner && names.includes?(owner) ? domain.try(&.nested_domain(owner)) : nil
        tag = owned_domain.try { |d| d.tag(tree, path) }
        unless tag
          description = names.join(" | ")
          raise ScalarMatchError.new(pattern.span, "native match pattern must be a variant of #{description}")
        end
        variant_name = tree.resolve(path.children.last).name.not_nil!
        full_path = "#{owner}::#{variant_name}"
        fields = owned_domain.not_nil!.fields_for(full_path)
        unless args.size == fields.size
          raise ScalarMatchError.new(pattern.span, "native match variant #{full_path} requires #{fields.size} payload patterns")
        end
        tests << ScalarMatchTest.new(offset, type, tag.to_s) if emit_test
        children = [] of ScalarPattern
        args.each_with_index do |arg, index|
          field = fields[index]
          children << parse_pattern!(tree, arg, field.type, domain, field.enum_name.try { |n| [n] } || [] of String,
            offset + field.offset, true, true, bindings, tests, used_names, next_slot)
        end
        return ScalarPattern.new(type, names, tag.to_s, children)
      end

      key, _ = literal_key!(pattern, type)
      tests << ScalarMatchTest.new(offset, type, key) if emit_test
      ScalarPattern.new(type, names, key, [] of ScalarPattern)
    end

    private def self.source_text(tree : SyntaxTree, node : SyntaxNode) : String
      span = node.span
      String.new(tree.revision.bytes[span.start_byte.to_i32...span.end_byte.to_i32])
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
