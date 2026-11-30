module AdamasV2
  # Stable values at the authored status and generated C boundary.
  enum HostedFrameStatus : Int32
    Ok               = 0
    TruncatedHeader  = 1
    TruncatedPayload = 2
    InvalidArgument  = 3

    def c_name : String
      "FRAME_#{to_s.underscore.upcase}"
    end
  end

  module HostedFrameABI
    RESULT_TAG = "decoded_frame"
    FIELDS     = {"kind", "payload_size"}
  end
end
