require "set"

module AdamasV2
  # Offsets are words relative to the containing variant's tag. A nested enum
  # owns its tag and its maximum payload, including padding.
  record ScalarVariantField, name : String, type : ScalarValueType, enum_name : String?, offset : Int32, width : Int32

  # A finite set of variants owned by one captured syntax tree. The tags are
  # compiler-private identities, independent of the authored enum values.
  class DeclaredFailureDomain
    @variants : Hash(String, Int32)
    @tags : Array(Int32)
    @tag_set : Set(Int32)
    @names : Array(String)

    def initialize(domains : DeclaredFailureDomains, names : Array(String))
      raise ArgumentError.new("a declared failure domain requires an exact source index") unless domains.class == DeclaredFailureDomains
      raise ArgumentError.new("a declared failure domain requires distinct declared types") if names.empty? || names.uniq.size != names.size
      @domains = domains
      @tree = domains.tree
      @names = names.dup
      @variants = {} of String => Int32
      names.each do |name|
        members = domains.variants_for(name) || raise ArgumentError.new("unknown declared failure type")
        members.each { |variant, tag| @variants[variant] = tag }
      end
      @tags = @variants.values
      @tag_set = @tags.to_set
    end

    def includes?(other : DeclaredFailureDomain) : Bool
      @tree.same?(other.tree) && other.tags.all? { |tag| @tag_set.includes?(tag) }
    end

    # Only the exact source-owned, two-segment path denotes a variant.
    def tag(tree : SyntaxTree, node : SyntaxNode) : Int32?
      return nil unless tree.same?(@tree) && node.kind.path? && !node.path_is_absolute && node.children.size == 2
      return nil unless tree.resolve(node.ref).same?(node)
      segments = node.children.map { |ref| tree.resolve(ref) }
      return nil unless segments.all?(&.kind.path_segment?)
      @variants["#{segments[0].name}::#{segments[1].name}"]?
    rescue ArgumentError | IndexError
      nil
    end

    def tags : Array(Int32)
      @tags.dup
    end

    def variants : Hash(String, Int32)
      @variants.dup
    end

    def fields_for(path : String) : Array(ScalarVariantField)
      @domains.fields_for(path)
    end

    def nested_domain(name : String) : DeclaredFailureDomain?
      return self if @names.size == 1 && @names.first == name
      return nil unless @domains.declaration_for(name)
      DeclaredFailureDomain.new(@domains, [name])
    end

    def payload_words : Int32
      @names.max_of { |name| @domains.payload_words_for(name) }
    end

    def has_payload? : Bool
      payload_words > 0
    end

    def bound_to?(tree : SyntaxTree) : Bool
      @tree.same?(tree)
    end

    def describe : String
      @names.join(" | ")
    end

    def type_names : Array(String)
      @names.dup
    end

    protected def tree : SyntaxTree
      @tree
    end
  end

  # Index simple root enums with distinct Int32 values and bounded, acyclic
  # scalar or declared-enum payloads. Other nominal forms remain unsupported.
  class DeclaredFailureDomains
    # These names already have meanings in the native scalar or Crystal
    # primitive profiles and cannot safely introduce a failure domain.
    RESERVED_NAMES = Set{
      "Bool", "Int", "UInt", "Int8", "Int16", "Int32", "Int64", "Int128",
      "UInt8", "UInt16", "UInt32", "UInt64", "UInt128", "Float32", "Float64",
      "Nil", "String", "Char", "Symbol", "Number", "ByteOffset", "ByteCount",
      "BorrowedBytes", "BorrowedInt32", "FrameStatus", "FrameOutput",
    }

    getter tree : SyntaxTree
    getter? match_enabled : Bool
    getter borrowed_field_span : SourceSpan?

    @by_name : Hash(String, Hash(String, Int32))
    @declarations : Hash(String, SyntaxNode)
    @occupied : Set(String)

    def initialize(@tree : SyntaxTree)
      raise ArgumentError.new("a declared failure index requires an exact syntax tree") unless @tree.class == SyntaxTree
      @by_name = {} of String => Hash(String, Int32)
      @declarations = {} of String => SyntaxNode
      @occupied = Set(String).new
      @fields = {} of String => Array(ScalarVariantField)
      @widths = {} of String => Int32
      @payload_words = 0_i32
      @match_enabled = @tree.language_profile.experimental_adamas? &&
                       @tree.nodes.any? { |node| (node.kind.case? && node.value == "match") || ScalarScopeSyntax.ownership?(@tree, node) }
      return unless @tree.language_profile.experimental_adamas?

      roots = root_nodes
      counts = Hash(String, Int32).new(0)
      roots.each do |node|
        if name = declared_root_name(node)
          counts[name] += 1
          @occupied << name
        end
      end
      # Collect declarations before resolving field types so forward references
      # work. Reject an entire type if any reachable layout is unsupported.
      candidates = {} of String => Tuple(SyntaxNode, Hash(String, Int32), Hash(String, Array(Tuple(String, String))))
      roots.each do |node|
        next unless node.kind.enum_def?
        name = simple_path_name(@tree.resolve(node.children.first))
        next unless name && counts[name] == 1 && !RESERVED_NAMES.includes?(name)
        values = enum_values(node, counts)
        fields = enum_fields(node)
        next unless values && fields
        candidates[name] = {node, values, fields}
      end

      layouts = {} of String => Hash(String, Array(ScalarVariantField))
      widths = {} of String => Int32
      depths = {} of String => Int32
      candidates.each_key do |name|
        resolve_layout(name, candidates, layouts, widths, depths, Set(String).new, counts)
      end
      next_tag = 0_i32
      @widths = widths
      candidates.each do |name, (node, values, _)|
        next unless layout = layouts[name]?
        variants = {} of String => Int32
        values.each_key do |member|
          path = "#{name}::#{member}"
          variants[path] = next_tag
          @fields[path] = layout[member]
          next_tag += 1
        end
        @by_name[name] = variants
        @declarations[name] = node
        @payload_words = Math.max(@payload_words, widths[name])
      end
    end

    getter payload_words : Int32

    def payload_words_for(name : String) : Int32
      @widths[name]? || 0
    end

    def fields_for(path : String) : Array(ScalarVariantField)
      @fields[path]?.try(&.dup) || [] of ScalarVariantField
    end

    def shadowed?(name : String) : Bool
      @occupied.includes?(name)
    end

    def variants_for(name : String) : Hash(String, Int32)?
      @by_name[name]?.try(&.dup)
    end

    def declaration_for(name : String) : SyntaxNode?
      @declarations[name]?
    end

    # Grouping is transparent and unions are finite sets of declared enums.
    # Repeated arms, aliases, scalar/nominal mixtures and qualified type paths
    # are refused until their semantics are modeled.
    def resolve(ref : NodeRef) : DeclaredFailureDomain?
      names = [] of String
      return nil unless collect_names(ref, names)
      return nil if names.empty? || names.uniq.size != names.size
      DeclaredFailureDomain.new(self, names)
    end

    private def root_nodes : Array(SyntaxNode)
      root = @tree.resolve(@tree.root)
      return [] of SyntaxNode if root.kind.nop?
      return [root] unless root.kind.expressions?
      root.children.map { |ref| @tree.resolve(ref) }
    end

    private def simple_path_name(node : SyntaxNode) : String?
      return nil unless node.kind.path? && !node.path_is_absolute && node.children.size == 1
      segment = @tree.resolve(node.children.first)
      segment.name if segment.kind.path_segment?
    end

    private def declared_root_name(node : SyntaxNode) : String?
      case node.kind
      when .enum_def?, .class_def?, .module_def?, .type_alias?
        root_binding_name(@tree.resolve(node.children.first))
      when .visibility_modifier?
        child = node.children.first?.try { |ref| @tree.resolve(ref) }
        child.try { |declaration| declared_root_name(declaration) }
      when .assign?
        node.children.first?.try { |ref| root_binding_name(@tree.resolve(ref)) }
      else
        nil
      end
    end

    # An absolute one-segment declaration still occupies the root name.
    # It is not admitted as a failure enum, but must prevent another
    # declaration of the same name from being treated as unique.
    private def root_binding_name(node : SyntaxNode) : String?
      return nil unless node.kind.path? && node.children.size == 1
      segment = @tree.resolve(node.children.first)
      segment.name if segment.kind.path_segment?
    end

    # Native scalar payloads are fixed-width words. Bound nested layouts to
    # keep recursive pattern checking and the native representation finite.
    MAX_PAYLOAD_WORDS = 64
    MAX_LAYOUT_DEPTH  = 32

    private def scalar_field_type(name : String, counts : Hash(String, Int32)) : ScalarValueType?
      return nil unless counts[name] == 0
      case name
      when "Bool"   then ScalarValueType::Bool
      when "Int32"  then ScalarValueType::Int32
      when "UInt32" then ScalarValueType::UInt32
      when "UInt64" then ScalarValueType::UInt64
      end
    end

    private def resolve_layout(
      name : String,
      candidates : Hash(String, Tuple(SyntaxNode, Hash(String, Int32), Hash(String, Array(Tuple(String, String))))),
      layouts : Hash(String, Hash(String, Array(ScalarVariantField))),
      widths : Hash(String, Int32),
      depths : Hash(String, Int32),
      visiting : Set(String),
      counts : Hash(String, Int32),
    ) : Bool
      return true if layouts.has_key?(name)
      return false if visiting.size >= MAX_LAYOUT_DEPTH || visiting.includes?(name)
      candidate = candidates[name]?
      return false unless candidate
      visiting << name
      begin
        result = {} of String => Array(ScalarVariantField)
        max_width = 0_i32
        depth = 1_i32
        candidate[2].each do |member, raw_fields|
          fields = [] of ScalarVariantField
          offset = 1_i32
          raw_fields.each do |field_name, type_name|
            if type = scalar_field_type(type_name, counts)
              width = 1_i32
              enum_name = nil
            else
              return false unless resolve_layout(type_name, candidates, layouts, widths, depths, visiting, counts)
              depth = Math.max(depth, depths[type_name] + 1)
              return false if depth > MAX_LAYOUT_DEPTH
              type = ScalarValueType::EnumValue
              width = 1 + widths[type_name]
              enum_name = type_name
            end
            return false if offset - 1 + width > MAX_PAYLOAD_WORDS
            fields << ScalarVariantField.new(field_name, type, enum_name, offset, width)
            offset += width
          end
          result[member] = fields
          max_width = Math.max(max_width, offset - 1)
        end
        layouts[name] = result
        widths[name] = max_width
        depths[name] = depth
        true
      ensure
        visiting.delete(name)
      end
    end

    private def enum_fields(node : SyntaxNode) : Hash(String, Array(Tuple(String, String)))?
      body = @tree.resolve(node.children.last)
      return nil unless body.kind.enum_body?
      result = {} of String => Array(Tuple(String, String))
      body.children.each do |ref|
        member = @tree.resolve(ref)
        return nil unless member.kind.enum_member? && (name = member.name)
        fields = [] of Tuple(String, String)
        if member.value == "payload"
          return nil if member.children.empty?
          used = Set(String).new
          member.children.each do |field_ref|
            field = @tree.resolve(field_ref)
            field_name = field.name
            return nil unless field.kind.enum_payload_field? && field_name && used.add?(field_name) && field.children.size == 1
            type_name = simple_path_name(@tree.resolve(field.children.first))
            return nil unless type_name
            @borrowed_field_span ||= @tree.resolve(field.children.first).span if type_name == "UInt32"
            fields << {field_name, type_name}
          end
        end
        result[name] = fields
      end
      result
    end

    private def enum_values(node : SyntaxNode, counts : Hash(String, Int32)) : Hash(String, Int32)?
      return nil unless node.children.size.in?(2, 3)
      if node.children.size == 3
        base = simple_path_name(@tree.resolve(node.children[1]))
        return nil unless base == "Int32" && counts["Int32"] == 0
      end
      body = @tree.resolve(node.children.last)
      return nil unless body.kind.enum_body? && !body.children.empty?
      values = {} of String => Int32
      used = Set(Int32).new
      previous : Int32? = nil
      body.children.each do |ref|
        member = @tree.resolve(ref)
        return nil unless member.kind.enum_member? && (name = member.name) && !values.has_key?(name)
        value = if member.value == "payload" || member.children.empty?
                  last = previous
                  return nil if last == Int32::MAX
                  last ? last + 1 : 0
                elsif member.value.nil? && member.children.size == 1
                  literal = @tree.resolve(member.children.first)
                  return nil unless literal.kind.number_literal?
                  literal.integer_literal.try(&.int32_value) || (return nil)
                else
                  return nil
                end
        return nil if used.includes?(value)
        used << value
        values[name] = value
        previous = value
      end
      values
    end

    private def collect_names(ref : NodeRef, names : Array(String)) : Bool
      node = @tree.resolve(ref)
      case node.kind
      when .path?
        name = simple_path_name(node)
        return false unless name && @by_name.has_key?(name)
        names << name
        true
      when .grouped_type?
        node.children.size == 1 && collect_names(node.children.first, names)
      when .union_type?
        node.children.size >= 2 && node.children.all? { |child| collect_names(child, names) }
      else
        false
      end
    end
  end
end
