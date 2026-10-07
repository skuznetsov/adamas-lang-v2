class Probe
private def initialize(
      @reference : FunctionRef | NominalStaticMethodRef,
      @transport_slot : Int32,
      symbol : String,
      @body : ScalarTree,
      parameter_types : Array(ScalarValueType),
      @result_type : ScalarValueType,
    )
  end
end
