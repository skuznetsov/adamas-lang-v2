module AdamasV2
  # A value that has not necessarily been published yet. An indexed access is
  # kept as ParsedIndexAccess until its caller either selects assignment or
  # needs an ordinary expression node.
  private class ExpressionValue
    getter node_ref : NodeRef?
    getter assignment_target : PlainAssignmentTarget?

    @materialized_ref : NodeRef?

    private def initialize(@node_ref : NodeRef?, @assignment_target : PlainAssignmentTarget?)
      @materialized_ref = @node_ref
    end

    def self.node(ref : NodeRef) : ExpressionValue
      new(ref, nil)
    end

    def self.pending(target : PlainAssignmentTarget) : ExpressionValue
      new(nil, target)
    end

    def span(session : ParseSession) : SourceSpan
      if ref = @node_ref || @materialized_ref
        session.span_for(ref)
      elsif target = @assignment_target
        target.span
      else
        raise ArgumentError.new("expression value requires a node or pending assignment target")
      end
    end

    def materialized_ref : NodeRef?
      @node_ref || @materialized_ref
    end

    # Every pending expression has one shared carrier object. Cache the single
    # materialization so lookahead/copies cannot append duplicate IndexReads.
    def cache_materialized!(ref : NodeRef) : NodeRef
      if existing = @materialized_ref
        raise ArgumentError.new("expression value was materialized more than once") unless existing == ref
        existing
      else
        @materialized_ref = ref
        ref
      end
    end

    def materialize(&build : PlainAssignmentTarget -> NodeRef) : NodeRef
      if ref = @node_ref || @materialized_ref
        return ref
      end

      target = @assignment_target || raise ArgumentError.new("expression value has no materializable target")
      cache_materialized!(yield target)
    end
  end

  private enum PlainAssignmentTargetKind
    Local
    Discard
    InstanceVariable
    ClassVariable
    Index
  end

  # The source-owned target is provisional until a shared assignment parser
  # consumes its exact operator. It contains no arena node.
  private struct PlainAssignmentTarget
    getter kind : PlainAssignmentTargetKind
    getter token : ParseToken?
    getter index_access : ParsedIndexAccess?
    getter prefix_consumed : Bool

    private def initialize(
      @kind : PlainAssignmentTargetKind,
      @token : ParseToken?,
      @index_access : ParsedIndexAccess?,
      @prefix_consumed : Bool,
    )
    end

    def self.local(token : ParseToken, prefix_consumed : Bool = false) : PlainAssignmentTarget
      new(PlainAssignmentTargetKind::Local, token, nil, prefix_consumed)
    end

    def self.discard(token : ParseToken, prefix_consumed : Bool = false) : PlainAssignmentTarget
      new(PlainAssignmentTargetKind::Discard, token, nil, prefix_consumed)
    end

    def self.instance_variable(token : ParseToken, prefix_consumed : Bool = false) : PlainAssignmentTarget
      new(PlainAssignmentTargetKind::InstanceVariable, token, nil, prefix_consumed)
    end

    def self.class_variable(token : ParseToken, prefix_consumed : Bool = false) : PlainAssignmentTarget
      new(PlainAssignmentTargetKind::ClassVariable, token, nil, prefix_consumed)
    end

    def self.index(access : ParsedIndexAccess, prefix_consumed : Bool = true) : PlainAssignmentTarget
      new(PlainAssignmentTargetKind::Index, nil, access, prefix_consumed)
    end

    def indexed? : Bool
      !@index_access.nil?
    end

    def span : SourceSpan
      if access = @index_access
        access.span
      elsif token = @token
        token.span
      else
        raise ArgumentError.new("plain assignment target has no source span")
      end
    end
  end
end
