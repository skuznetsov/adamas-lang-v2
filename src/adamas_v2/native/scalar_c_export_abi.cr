require "./scalar_ir"

module AdamasV2
  struct ScalarCExportABI
    # Both borrows last for the calling extent. Their permitted accesses differ.
    enum BorrowAccess
      ReadOnly
      StagedOutput
    end

    getter kind : ScalarExportKind
    getter result_type : ScalarValueType

    @parameter_types : Array(ScalarValueType)

    private def initialize(@kind : ScalarExportKind, parameters : Array(ScalarValueType), @result_type : ScalarValueType)
      @parameter_types = parameters.dup
    end

    def self.capture(parameters : Array(ScalarValueType), result : ScalarValueType) : self?
      if kind = classify(parameters, result)
        new(kind, parameters, result)
      end
    end

    def matches?(parameters : Array(ScalarValueType), result : ScalarValueType) : Bool
      @parameter_types == parameters && @result_type == result
    end

    def each_parameter(& : ScalarValueType, BorrowAccess?, Int32 ->) : Nil
      @parameter_types.each_with_index do |type, index|
        access = case type
                 when .borrowed_bytes? then BorrowAccess::ReadOnly
                 when .frame_output?   then BorrowAccess::StagedOutput
                 end
        yield type, access, index
      end
    end

    private def self.classify(parameters : Array(ScalarValueType), result : ScalarValueType) : ScalarExportKind?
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
