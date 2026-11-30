require "./scalar_ir"

module AdamasV2
  module ScalarCExportABI
    def self.supported?(parameters : Array(ScalarValueType), result : ScalarValueType) : Bool
      !kind(parameters, result).nil?
    end

    def self.kind(parameters : Array(ScalarValueType), result : ScalarValueType) : ScalarExportKind?
      return ScalarExportKind::Scalar if result.integer? && parameters.all?(&.integer?)
      return unless parameters.first?.try(&.borrowed_bytes?)

      if result.frame_status? && parameters.size == 2 && parameters.last.frame_output?
        ScalarExportKind::HostedFrame
      elsif result.u_int32? && parameters.each_with_index.all? { |type, index| index == 0 || type.integer? }
        ScalarExportKind::BorrowedBytes
      end
    end
  end
end
