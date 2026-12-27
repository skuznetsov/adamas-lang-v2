require "./scalar_ir"
require "./scalar_status_map"

module AdamasV2
  struct ScalarCExportABI
    # Both borrows last for the calling extent. Their permitted accesses differ.
    enum BorrowAccess
      ReadOnly
      StagedOutput
      ExclusiveInt32
    end

    getter kind : ScalarExportKind
    getter result_type : ScalarValueType
    getter status_map : ScalarStatusMap?

    @parameter_types : Array(ScalarValueType)

    private def initialize(@kind : ScalarExportKind, parameters : Array(ScalarValueType), @result_type : ScalarValueType, @status_map : ScalarStatusMap?)
      @parameter_types = parameters.dup
    end

    def self.capture(parameters : Array(ScalarValueType), result : ScalarValueType, status_map : ScalarStatusMap? = nil) : self?
      return if status_map && result != ScalarValueType::Int32
      if kind = classify(parameters, result)
        return if status_map && !kind.scalar?
        new(kind, parameters, result, status_map)
      end
    end

    def matches?(parameters : Array(ScalarValueType), result : ScalarValueType) : Bool
      @parameter_types == parameters && @result_type == result
    end

    def same_abi?(other : ScalarCExportABI) : Bool
      return false unless @kind == other.kind && matches?(other.parameter_types, other.result_type)
      current = @status_map
      theirs = other.status_map
      current ? (theirs ? current.same_mapping?(theirs) : false) : theirs.nil?
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end

    def each_parameter(& : ScalarValueType, BorrowAccess?, Int32 ->) : Nil
      @parameter_types.each_with_index do |type, index|
        access = case type
                 when .borrowed_bytes? then BorrowAccess::ReadOnly
                 when .frame_output?   then BorrowAccess::StagedOutput
                 when .borrowed_int32? then BorrowAccess::ExclusiveInt32
                 end
        yield type, access, index
      end
    end

    private def self.classify(parameters : Array(ScalarValueType), result : ScalarValueType) : ScalarExportKind?
      return ScalarExportKind::Scalar if result.integer? && parameters.all?(&.integer?)
      if parameters.first?.try(&.borrowed_int32?) && result.int32? && parameters.skip(1).all?(&.integer?)
        return ScalarExportKind::BorrowedInt32
      end
      return unless parameters.first?.try(&.borrowed_bytes?)

      if result.frame_status? && parameters.size == 2 && parameters.last.frame_output?
        ScalarExportKind::HostedFrame
      elsif result.u_int32? && parameters.each_with_index.all? { |type, index| index == 0 || type.integer? }
        ScalarExportKind::BorrowedBytes
      end
    end
  end
end
