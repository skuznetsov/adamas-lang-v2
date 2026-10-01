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

  private class NominalCapturedInventory
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter node_count : Int64
    getter declarations : Array(NominalDeclarationFact)
    getter require_refs : Array(NodeRef)
    getter paths : Hash(NodeRef, NominalCapturedPath)

    def initialize(@revision : SourceRevision, @arena_id : ArenaId, @node_count : Int64, declarations : Array(NominalDeclarationFact), requires : Array(NodeRef), paths : Hash(NodeRef, NominalCapturedPath))
      @declarations = declarations.dup
      @require_refs = requires.dup
      @paths = paths.dup
    end
  end

  private class NominalCapturedUnitInventoryCollector
    @result : ParseResult
    @tree : SyntaxTree
    @paths : Hash(NodeRef, NominalCapturedPath)
    @declarations : Array(NominalDeclarationFact)
    @require_refs : Array(NodeRef)
    @next_ordinal : Int32

    private def initialize(@result : ParseResult, @tree : SyntaxTree)
      @paths = {} of NodeRef => NominalCapturedPath
      @declarations = [] of NominalDeclarationFact
      @require_refs = [] of NodeRef
      @next_ordinal = 0
    end

    def self.collect(result : ParseResult) : NominalCapturedInventory?
      tree = result.tree
      return nil unless result.status.complete? && tree
      return nil unless tree.revision.id == result.revision.id

      begin
        tree.arena_id.validate_for!(result.revision)
        collector = new(result, tree)
        collector.collect
      rescue ArgumentError | IndexError
        nil
      end
    end

    def collect : NominalCapturedInventory?
      validate_tree_ownership
      index_all_paths
      walk(@tree.root, nil, nil)
      NominalCapturedInventory.new(@result.revision, @tree.arena_id, @tree.nodes.size.to_i64, @declarations, @require_refs, @paths)
    end

    private def validate_tree_ownership : Nil
      nodes = @tree.nodes
      @tree.root.validate_for!(@tree.arena_id, nodes.size.to_i64)
      nodes.each_with_index do |node, index|
        node.ref.validate_for!(@tree.arena_id, nodes.size.to_i64)
        raise ArgumentError.new("syntax node ref index mismatch") unless node.ref.index == index.to_i64
        node.span.validate_for!(@result.revision)
        node.end_span.try(&.validate_for!(@result.revision))
        node.children.each do |child_ref|
          child_ref.validate_for!(@tree.arena_id, index.to_i64)
          @tree.resolve(child_ref).span.validate_for!(@result.revision)
        end
      end
    end

    private def index_all_paths : Nil
      @tree.nodes.each do |node|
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

    private def walk(ref : NodeRef, lexical_owner_ref : NodeRef?, visibility : DeclarationVisibility?) : Nil
      node = @tree.resolve(ref)
      case node.kind
      when .expressions?, .nominal_body?
        node.children.each { |child| walk(child, lexical_owner_ref, visibility) }
      when .require?
        @require_refs << node.ref
      when .visibility_modifier?
        declaration_ref = node.children.first?
        if child = declaration_ref
          walk(child, lexical_owner_ref, node.visibility)
        end
      when .module_def?, .class_def?, .enum_def?
        record_declaration(node, lexical_owner_ref, visibility)
        body = @tree.resolve(node.children.last)
        walk(body.ref, node.ref, nil)
      else
        # The admitted grammar only permits nominal declarations (or visibility
        # wrappers) in NominalBody. Other expression forms cannot add nominal
        # registration events in this parser slice.
        nil
      end
    end

    private def record_declaration(node : SyntaxNode, lexical_owner_ref : NodeRef?, visibility : DeclarationVisibility?) : Nil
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

      @declarations << NominalDeclarationFact.new(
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
    end
  end
end
