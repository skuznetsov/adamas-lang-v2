require "./scalar_call_target"

module AdamasV2
  # A checked source-call decision. The scalar lowerer consumes this only
  # after every actual argument has been lowered and typed.
  class ScalarSourceCallResolution
    getter call_target : ScalarCallTarget
    getter result_type : ScalarValueType

    @parameter_types : Array(ScalarValueType)

    def initialize(
      @call_target : ScalarCallTarget,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
    )
      @parameter_types = parameter_types.dup
      raise ArgumentError.new("source-call result type must carry a value") if @result_type.no_value?
      raise ArgumentError.new("source-call parameter types must carry values") if @parameter_types.any?(&.no_value?)
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end
  end

  # The project graph adapter maps exact syntax references through its retained
  # source/HIR bridge, then asks the semantic batch session to select or record
  # the operation. It must raise ScalarCallResolutionError on refusal.
  abstract class ScalarSourceCallResolver
    abstract def resolve_source_call(
      syntax_tree : SyntaxTree,
      call_ref : NodeRef,
      argument_refs : Array(NodeRef),
      argument_types : Array(ScalarValueType),
      budget : ScalarCompileBudget?,
    ) : ScalarSourceCallResolution

    abstract def record_primitive(
      syntax_tree : SyntaxTree,
      operator_ref : NodeRef,
      operand_refs : Array(NodeRef),
      operand_types : Array(ScalarValueType),
      result_type : ScalarValueType,
      budget : ScalarCompileBudget?,
    ) : Nil
  end
end
