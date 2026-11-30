require "./scalar_ir"

module AdamasV2
  module ScalarCExportABI
    def self.supported?(parameters : Array(ScalarValueType), result : ScalarValueType) : Bool
      (result.integer? && parameters.all?(&.integer?)) || borrowed_signature?(parameters, result)
    end

    def self.borrowed_signature?(parameters : Array(ScalarValueType), result : ScalarValueType) : Bool
      result.u_int32? && parameters.first?.try(&.borrowed_bytes?) == true &&
        parameters.each_with_index.all? { |type, index| index == 0 || type.integer? }
    end
  end
end
