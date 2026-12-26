require "set"

module AdamasV2
  # A finite set of variants owned by one captured syntax tree. The tags are
  # compiler-private identities, independent of the authored enum values.
  class DeclaredFailureDomain
    @variants : Hash(String, Int32)
    @tags : Array(Int32)
    @tag_set : Set(Int32)
    @names : Array(String)

    def initialize(domains : DeclaredFailureDomains, names : Array(String))
      raise ArgumentError.new("a declared failure domain requires distinct declared types") if names.empty? || names.uniq.size != names.size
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

  # Index only simple root enum declarations. A name is admitted only when
  # exactly one root declaration owns it and every member is a distinct unit
  # variant with an Int32 value. Other nominal syntax remains outside the slice.
  class DeclaredFailureDomains
    # These names already have meanings in the native scalar or Crystal
    # primitive profiles and cannot safely introduce a failure domain.
    RESERVED_NAMES = Set{
      "Bool", "Int", "UInt", "Int8", "Int16", "Int32", "Int64", "Int128",
      "UInt8", "UInt16", "UInt32", "UInt64", "UInt128", "Float32", "Float64",
      "Nil", "String", "Char", "Symbol", "Number", "ByteOffset", "ByteCount",
      "BorrowedBytes", "FrameStatus", "FrameOutput",
    }

    getter tree : SyntaxTree
    getter? match_enabled : Bool

    @by_name : Hash(String, Hash(String, Int32))
    @declarations : Hash(String, SyntaxNode)
    @occupied : Set(String)

    def initialize(@tree : SyntaxTree)
      @by_name = {} of String => Hash(String, Int32)
      @declarations = {} of String => SyntaxNode
      @occupied = Set(String).new
      @match_enabled = @tree.language_profile.experimental_adamas? &&
                       @tree.nodes.any? { |node| node.kind.case? && node.value == "match" }
      return unless @tree.language_profile.experimental_adamas?

      roots = root_nodes
      counts = Hash(String, Int32).new(0)
      roots.each do |node|
        if name = declared_root_name(node)
          counts[name] += 1
          @occupied << name
        end
      end
      next_tag = 0_i32
      roots.each do |node|
        next unless node.kind.enum_def?
        name = simple_path_name(@tree.resolve(node.children.first))
        next unless name && counts[name] == 1 && !RESERVED_NAMES.includes?(name)
        values = enum_values(node, counts)
        next unless values
        variants = {} of String => Int32
        values.each_key do |member|
          variants["#{name}::#{member}"] = next_tag
          next_tag += 1
        end
        @by_name[name] = variants
        @declarations[name] = node
      end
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
        value = if member.children.empty?
                  last = previous
                  return nil if last == Int32::MAX
                  last ? last + 1 : 0
                elsif member.children.size == 1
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
