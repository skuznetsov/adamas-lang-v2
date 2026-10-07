module AdamasV2
  private class NominalCapturedPath
    getter ref : NodeRef
    getter absolute : Bool
    getter segment_refs : Array(NodeRef)
    getter names : Array(String)

    def initialize(@ref : NodeRef, @absolute : Bool, refs : Array(NodeRef), names : Array(String))
      @segment_refs = refs.dup
      @names = names.dup
    end
  end

  private class NominalDeclarationFact
    getter node_ref : NodeRef
    getter name_path_ref : NodeRef
    getter declaration_span : SourceSpan
    getter kind : NominalKind
    getter is_abstract : Bool
    getter lexical_owner_ref : NodeRef?
    getter event_ordinal : Int32
    getter path : NominalCapturedPath
    getter generic_header : NominalGenericHeader?
    getter has_explicit_superclass : Bool
    getter has_explicit_enum_base : Bool
    getter visibility : DeclarationVisibility?

    def initialize(
      @node_ref : NodeRef,
      @name_path_ref : NodeRef,
      @declaration_span : SourceSpan,
      @kind : NominalKind,
      @is_abstract : Bool,
      @lexical_owner_ref : NodeRef?,
      @event_ordinal : Int32,
      @path : NominalCapturedPath,
      @generic_header : NominalGenericHeader?,
      @has_explicit_superclass : Bool,
      @has_explicit_enum_base : Bool,
      @visibility : DeclarationVisibility?,
    )
    end
  end

  private class NominalCapturedEvent
    getter declaration : NominalDeclarationFact?
    getter require_ref : NodeRef?
    getter source_event_ordinal : Int32

    def initialize(@declaration : NominalDeclarationFact?, @require_ref : NodeRef?, @source_event_ordinal : Int32)
      raise ArgumentError.new("captured event must contain exactly one payload") if @declaration.nil? == @require_ref.nil?
    end
  end

  private class NominalCapturedInventory
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter node_count : Int64
    getter declarations : Array(NominalDeclarationFact)
    getter require_refs : Array(NodeRef)
    getter events : Array(NominalCapturedEvent)
    getter paths : Hash(NodeRef, NominalCapturedPath)

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @node_count : Int64,
      declarations : Array(NominalDeclarationFact),
      requires : Array(NodeRef),
      events : Array(NominalCapturedEvent),
      paths : Hash(NodeRef, NominalCapturedPath),
    )
      @declarations = declarations.dup
      @require_refs = requires.dup
      @events = events.dup
      @paths = paths.dup
    end
  end

  private abstract class NominalInventoryCollectionResult
  end

  private class NominalInventoryCollected < NominalInventoryCollectionResult
    getter inventory : NominalCapturedInventory

    def initialize(@inventory : NominalCapturedInventory)
    end
  end

  private class NominalInventoryMalformed < NominalInventoryCollectionResult
  end

  private class NominalInventoryLimitExceeded < NominalInventoryCollectionResult
  end

  private class NominalInventoryBudgetExceeded < Exception
  end

  private class NominalCapturedUnitInventoryCollector
    @result : ParseResult
    @tree : SyntaxTree
    @nodes : Array(SyntaxNode)
    @paths : Hash(NodeRef, NominalCapturedPath)
    @declarations : Array(NominalDeclarationFact)
    @require_refs : Array(NodeRef)
    @events : Array(NominalCapturedEvent)
    @next_ordinal : Int32
    @next_source_event_ordinal : Int32
    @max_nodes : Int64?
    @max_require_edges : Int64?
    @max_events : Int64?
    @max_ast_depth : Int32?

    private def initialize(
      @result : ParseResult,
      @tree : SyntaxTree,
      @nodes : Array(SyntaxNode),
      @max_nodes : Int64?,
      @max_require_edges : Int64?,
      @max_events : Int64?,
      @max_ast_depth : Int32?,
    )
      @paths = {} of NodeRef => NominalCapturedPath
      @declarations = [] of NominalDeclarationFact
      @require_refs = [] of NodeRef
      @events = [] of NominalCapturedEvent
      @next_ordinal = 0
      @next_source_event_ordinal = 0
    end

    def self.collect(result : ParseResult) : NominalCapturedInventory?
      outcome = collect_bounded(result, nil, nil, nil, nil)
      outcome.is_a?(NominalInventoryCollected) ? outcome.inventory : nil
    end

    def self.collect_bounded(
      result : ParseResult,
      max_nodes : Int64?,
      max_require_edges : Int64?,
      max_events : Int64?,
      max_ast_depth : Int32?,
    ) : NominalInventoryCollectionResult
      tree = result.tree
      return NominalInventoryMalformed.new unless result.status.complete? && tree
      # This shared collector deliberately retains the historical one-unit
      # builder's subclass compatibility. Project input validation enforces
      # exact concrete tree/revision types before invoking the bounded path.
      return NominalInventoryMalformed.new unless tree.revision.id == result.revision.id
      return NominalInventoryLimitExceeded.new if max_nodes && tree.node_count > max_nodes

      begin
        tree.arena_id.validate_for!(result.revision)
        nodes = tree.nodes
        collector = new(result, tree, nodes, max_nodes, max_require_edges, max_events, max_ast_depth)
        collector.collect
      rescue ArgumentError | IndexError
        NominalInventoryMalformed.new
      end
    end

    def collect : NominalInventoryCollectionResult
      validate_tree_ownership
      return NominalInventoryLimitExceeded.new unless within_ast_depth?
      index_all_paths
      collect_events
      NominalInventoryCollected.new(
        NominalCapturedInventory.new(
          @result.revision,
          @tree.arena_id,
          @tree.node_count,
          @declarations,
          @require_refs,
          @events,
          @paths
        )
      )
    rescue NominalInventoryBudgetExceeded
      NominalInventoryLimitExceeded.new
    end

    private def validate_tree_ownership : Nil
      @tree.root.validate_for!(@tree.arena_id, @nodes.size.to_i64)
      @nodes.each_with_index do |node, index|
        node.ref.validate_for!(@tree.arena_id, @nodes.size.to_i64)
        raise ArgumentError.new("syntax node ref index mismatch") unless node.ref.index == index.to_i64
        node.span.validate_for!(@result.revision)
        node.end_span.try(&.validate_for!(@result.revision))
        node.children.each do |child_ref|
          child_ref.validate_for!(@tree.arena_id, index.to_i64)
          @tree.resolve(child_ref).span.validate_for!(@result.revision)
        end
      end
    end

    private def within_ast_depth? : Bool
      limit = @max_ast_depth
      return true unless limit

      stack = [{@tree.root, 1_i32}] of Tuple(NodeRef, Int32)
      until stack.empty?
        ref, depth = stack.pop
        return false if depth > limit
        node = @tree.resolve(ref)
        node.children.each do |child|
          return false if depth >= limit
          stack << {child, depth + 1}
        end
      end
      true
    end

    private def index_all_paths : Nil
      @nodes.each do |node|
        next unless node.kind.path?

        refs = node.children
        names = refs.map do |ref|
          segment = @tree.resolve(ref)
          raise ArgumentError.new("path child is not a named segment") unless segment.kind.path_segment? && segment.name
          segment.name.not_nil!
        end
        @paths[node.ref] = NominalCapturedPath.new(node.ref, node.path_is_absolute, refs, names)
      end
    end

    private def collect_events : Nil
      # This stack carries only admitted registration context. Unsupported
      # subtrees remain invisible to nominal collection, as in the legacy walk.
      stack = [{@tree.root, nil, nil}] of Tuple(NodeRef, NodeRef?, DeclarationVisibility?)
      until stack.empty?
        ref, lexical_owner, visibility = stack.pop
        node = @tree.resolve(ref)
        case node.kind
        when .expressions?, .nominal_body?
          push_children(stack, node.children, lexical_owner, visibility)
        when .require?
          ensure_capacity!(@max_require_edges, @require_refs.size.to_i64 + 1_i64)
          ensure_capacity!(@max_events, @events.size.to_i64 + 1_i64)
          @require_refs << node.ref
          @events << NominalCapturedEvent.new(nil, node.ref, next_source_event_ordinal)
        when .visibility_modifier?
          if child = node.children.first?
            stack << {child, lexical_owner, node.visibility}
          end
        when .module_def?, .class_def?, .enum_def?
          ensure_capacity!(@max_events, @events.size.to_i64 + 1_i64)
          fact = record_declaration(node, lexical_owner, visibility)
          @events << NominalCapturedEvent.new(fact, nil, next_source_event_ordinal)
          body = @tree.resolve(node.children.last)
          stack << {body.ref, node.ref, nil}
        else
          # Keep legacy registration context narrow.
        end
      end
    end

    private def next_source_event_ordinal : Int32
      value = @next_source_event_ordinal
      @next_source_event_ordinal += 1
      value
    end

    private def push_children(
      stack : Array(Tuple(NodeRef, NodeRef?, DeclarationVisibility?)),
      children : Array(NodeRef),
      lexical_owner : NodeRef?,
      visibility : DeclarationVisibility?,
    ) : Nil
      (children.size - 1).downto(0) do |index|
        stack << {children[index], lexical_owner, visibility}
      end unless children.empty?
    end

    private def ensure_capacity!(limit : Int64?, needed : Int64) : Nil
      raise NominalInventoryBudgetExceeded.new if limit && needed > limit
    end

    private def record_declaration(node : SyntaxNode, lexical_owner_ref : NodeRef?, visibility : DeclarationVisibility?) : NominalDeclarationFact
      name_path_ref = node.children.first
      path = @paths[name_path_ref]?
      raise ArgumentError.new("nominal declaration is missing its indexed name path") unless path

      type_parameters = node.children.find do |child_ref|
        @tree.resolve(child_ref).kind.type_parameter_list?
      end
      generic_header = if type_parameter_ref = type_parameters
                         parameter_list = @tree.resolve(type_parameter_ref)
                         names = parameter_list.children.compact_map { |ref| @tree.resolve(ref).name }
                         raise ArgumentError.new("type parameter list contains an unnamed parameter") unless names.size == parameter_list.children.size
                         NominalGenericHeader.new(type_parameter_ref, names)
                       end

      has_superclass = false
      has_enum_base = false
      node.children[1...-1].each do |child_ref|
        child = @tree.resolve(child_ref)
        next unless child.kind.path?
        if node.kind.class_def?
          has_superclass = true
        elsif node.kind.enum_def?
          has_enum_base = true
        end
      end

      kind = if node.kind.module_def?
               NominalKind::Module
             elsif node.kind.enum_def?
               NominalKind::Enum
             elsif node.is_struct
               NominalKind::Struct
             else
               NominalKind::Class
             end

      fact = NominalDeclarationFact.new(
        node.ref,
        name_path_ref,
        node.span,
        kind,
        node.is_abstract,
        lexical_owner_ref,
        @next_ordinal,
        path,
        generic_header,
        has_superclass,
        has_enum_base,
        visibility
      )
      @next_ordinal += 1
      @declarations << fact
      fact
    end
  end
end
