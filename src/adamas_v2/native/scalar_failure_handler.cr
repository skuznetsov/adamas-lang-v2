require "./declared_failure_domain"

module AdamasV2
  # Callee arguments precede lazy arms. A C mapping has no value arms.
  class ScalarFailureHandler
    getter keyword : String

    private def initialize(@keyword : String, @tags : Array(Int32), @arms : Array(NodeRef))
    end

    def tags : Array(Int32)
      @tags.dup
    end

    def arms : Array(NodeRef)
      @arms.dup
    end

    def status_export? : Bool
      @keyword == "export_result"
    end

    def self.capture(tree : SyntaxTree, wrapper : SyntaxNode, domain : DeclaredFailureDomain?,
                     result_type : ScalarValueType, status_map : ScalarStatusMap?) : self
      refs = wrapper.children
      unless tree.language_profile.experimental_adamas? && wrapper.kind.call? &&
             wrapper.call_form.try(&.parenthesized_direct?) && !refs.empty?
        raise ArgumentError.new("a failure handler requires a direct call")
      end
      if domain.try(&.has_payload?)
        raise ArgumentError.new("use match to handle errors with fields")
      end
      if wrapper.name == "export_result"
        unless status_map && domain && domain.same?(status_map.domain) && result_type.int32?
          raise ArgumentError.new("export_result requires the mapped fallible call of the root C export")
        end
        return new("export_result", status_map.tags, [] of NodeRef)
      end
      raise ArgumentError.new("expected a handle expression") unless wrapper.name == "handle"
      unless domain
        raise ArgumentError.new("a primitive error requires exactly one fallback expression") unless refs.size == 2
        raise ArgumentError.new("a frame error requires a declared error type") if result_type.frame_status?
        return new("handle", [] of Int32, [refs.last])
      end
      tags = [] of Int32
      seen = Set(Int32).new
      statuses = Set(HostedFrameStatus).new
      arms = [] of NodeRef
      refs.skip(1).each do |ref|
        arm = tree.resolve(ref)
        unless arm.kind.call? && arm.name == "on" && arm.call_form.try(&.parenthesized_direct?) && arm.child_count == 2
          raise ArgumentError.new("a declared error requires on(Error::Variant, value) arms")
        end
        key, value = arm.children
        tag = domain.tag(tree, tree.resolve(key)) || raise ArgumentError.new("handler variant is outside #{domain.describe}")
        raise ArgumentError.new("duplicate error variant in handler") unless seen.add?(tag)
        tags << tag
        if result_type.frame_status?
          status = ScalarExportSyntax.frame_status(tree, tree.resolve(value))
          unless status && !status.in?(HostedFrameStatus::Ok, HostedFrameStatus::InvalidArgument) && statuses.add?(status)
            raise ArgumentError.new("frame errors require distinct, non-reserved FrameStatus values")
          end
        end
        arms << value
      end
      raise ArgumentError.new("handler must cover every variant of #{domain.describe}") unless tags.size == domain.tags.size
      new("handle", tags, arms)
    end
  end
end
