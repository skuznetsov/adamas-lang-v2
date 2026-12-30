require "set"

module AdamasV2
  # A structurally valid, revision-owned arena. Nodes can only be retrieved
  # with a handle whose owner and index match this arena; Parser.parse owns
  # language admission for its returned trees.
  class SyntaxTree
    getter revision : SourceRevision
    getter arena_id : ArenaId
    getter root : NodeRef
    getter language_profile : SourceLanguageProfile

    @nodes : Array(SyntaxNode)
    @if_chain_members : Set(NodeRef)
    @receiver_brace_postfix_control_members : Set(NodeRef)
    @proc_if_consumer_members : Set(NodeRef)
    @named_call_argument_members : Set(NodeRef)
    @root_c_exports : Array(SyntaxNode)
    @module_exports : Set(NodeRef)
    @adamas_root_names : Set(String)?
    @adamas_async_workers : Hash(String, SourceSpan)?

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @root : NodeRef,
      nodes : Array(SyntaxNode),
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @nodes = nodes.dup
      @if_chain_members, @receiver_brace_postfix_control_members, @proc_if_consumer_members, @named_call_argument_members, @root_c_exports, @module_exports, @adamas_async_workers = SyntaxTreeValidator.new(@revision, @arena_id, @root, @nodes, @language_profile).validate!
      # A direct call can have contextual meaning in Adamas. Index explicit
      # declarations once so deciding that meaning never rescans a whole file.
      if @language_profile.experimental_adamas?
        names = Set(String).new
        root = resolve(@root)
        refs = root.kind.expressions? ? root.children : [@root]
        refs.each do |ref|
          node = resolve(ref)
          next unless node.kind.function_def? || node.kind.method_def?
          if name = node.name
            names << name
          end
        end
        @adamas_root_names = names
      end
    end

    def adamas_root_callable?(name : String) : Bool
      @adamas_root_names.try(&.includes?(name)) == true
    end

    def adamas_async_worker?(name : String?) : Bool
      !!(name && @adamas_async_workers.try(&.has_key?(name)))
    end

    def first_async_worker_span : SourceSpan?
      @adamas_async_workers.try(&.first?).try(&.last)
    end

    def nodes : Array(SyntaxNode)
      @nodes.dup
    end

    def node_count : Int64
      @nodes.size.to_i64
    end

    def resolve(ref : NodeRef) : SyntaxNode
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @nodes[ref.index.to_i32]
    end

    # The arena is ordered child first. Look up the parent on demand so
    # diagnostics do not require a reverse index on every syntax tree.
    def parent_of(ref : NodeRef) : SyntaxNode?
      child = resolve(ref)
      ((ref.index.to_i32 + 1)...@nodes.size).each do |index|
        candidate = @nodes[index]
        next unless candidate.span.start_byte <= child.span.start_byte && candidate.span.end_byte >= child.span.end_byte
        return candidate if candidate.children.includes?(ref)
      end
      nil
    end

    def if_chain_member?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @if_chain_members.includes?(ref)
    end

    def receiver_brace_postfix_control_member?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @receiver_brace_postfix_control_members.includes?(ref)
    end

    # Historical query retained for ProcLiteral consumers. This is not parser
    # admission for assignment-RHS If syntax.
    def assignment_rhs_if_member?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @proc_if_consumer_members.includes?(ref)
    end

    def named_call_argument_member?(ref : NodeRef) : Bool
      ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @named_call_argument_members.includes?(ref)
    end

    # Direct root `fun` declarations whose opener, typed FunctionDef shape,
    # complete body, end token, and ownership were all source-authenticated.
    def root_c_exports : Array(SyntaxNode)
      @root_c_exports.dup
    end

    # True only for an exact tree-owned FunctionDef that the validator
    # authenticated as a direct root `export def` declaration.
    def module_export?(node : SyntaxNode) : Bool
      node.ref.validate_for!(@arena_id, @nodes.size.to_i64)
      @module_exports.includes?(node.ref) && resolve(node.ref).same?(node)
    rescue ArgumentError
      false
    end

    def has_module_exports? : Bool
      !@module_exports.empty?
    end
  end
end
