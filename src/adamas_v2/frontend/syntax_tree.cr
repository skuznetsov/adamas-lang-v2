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

    def initialize(
      @revision : SourceRevision,
      @arena_id : ArenaId,
      @root : NodeRef,
      nodes : Array(SyntaxNode),
      *,
      @language_profile : SourceLanguageProfile = SourceLanguageProfile::Crystal,
    )
      @nodes = nodes.dup
      @if_chain_members, @receiver_brace_postfix_control_members, @proc_if_consumer_members, @named_call_argument_members, @root_c_exports = SyntaxTreeValidator.new(@revision, @arena_id, @root, @nodes, @language_profile).validate!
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
  end
end
