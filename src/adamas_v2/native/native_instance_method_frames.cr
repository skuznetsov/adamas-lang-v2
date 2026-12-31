require "./native_instance_ownership"

module AdamasV2
  class NativeInstanceContractError < Exception
    getter span : SourceSpan

    def initialize(message : String, @span : SourceSpan)
      super(message)
    end
  end

  # These are source-level storage obligations. They apply before a request
  # for collector storage exists, in every optimization and runtime mode.
  class NativeInstanceOwnership
    record MethodFrame, bytes : UInt64, peak_bytes : UInt64, deepest : ProjectNativeInstanceMethod?

    private alias Frames = Hash(ProjectNativeInstanceMethod, MethodFrame)
    private alias Classes = Hash(ProjectNativeInstanceTypeKey, ProjectNativeInstancePlannedClass)

    # Never accept cached proof data from a caller. Reconstruct the closure
    # from the same catalog and target layouts that emission will consume.
    def self.contract_frames(plan : ProjectNativeInstanceEmissionPlan) : Frames
      frames = Frames.new
      inventory = plan.program.inventory
      roots = inventory.no_alloc_methods
      return frames if roots.empty?
      plan.validate!
      methods = plan.method_irs.to_h { |ir| {ir.method, ir} }
      classes = plan.planned_classes.to_h { |entry| {entry.klass.type_key, entry} }
      roots.each do |root|
        prove_frame(root, methods, classes, frames, [] of ProjectNativeInstanceMethod)
      end
      frames
    end

    private def self.prove_frame(
      method : ProjectNativeInstanceMethod,
      methods : MethodCatalog,
      classes : Classes,
      frames : Frames,
      path : Array(ProjectNativeInstanceMethod),
    ) : MethodFrame
      if cached = frames[method]?
        return cached
      end
      ir = methods[method]? || raise ProjectNativeInstanceEmissionPlanError.new("MissingContract", "method contract has no sealed body")
      unless allocation = ir.allocation
        # A recursive call adds no object. The walk that reached the method
        # first checks its operations.
        return MethodFrame.new(0_u64, 0_u64, nil) if path.includes?(method)
        # Admitting a new backend operation must not silently establish its
        # allocation effect. Sealed reference tails contain no operations and
        # can only target other such tails. Record the whole cycle iteratively.
        ir.operations.each do |op|
          case op.kind
          when .inner_call?
            path << method
            callee = prove_frame(op.inner_call.not_nil!.target.method, methods, classes, frames, path)
            reject_frame(ir, path, op, "the called method creates objects") unless callee.peak_bytes == 0
            path.pop
          when .field_read?, .field_write?, .array_read?, .array_write?,
               .constant_int32?, .local_read?, .local_write?, .int32_arithmetic?, .return_value?,
               .field_if?, .field_else?, .field_end?, .loop_start?, .loop_condition?, .loop_forever?, .loop_end?,
               .condition_test?, .jump?, .jump_label?
          else
            reject_frame(ir, path + [method], op, "unknown allocation effect for #{op.kind}")
          end
        end
        leaf = ir
        until frames.has_key?(leaf.method)
          frames[leaf.method] = MethodFrame.new(0_u64, 0_u64, nil)
          break unless edge = leaf.reference_tail.try(&.call)
          leaf = methods[edge.target]
        end
        return frames[method]
      end
      if path.includes?(method)
        reject_frame(ir, path + [method], allocation, "recursive object storage has no finite bound")
      end
      path << method
      unless method.result_type.kind.int32?
        reject_frame(ir, path, ir.returned_local_allocation || allocation, "fresh object escapes the invocation through its result")
      end
      if ir.inventory.class_for_path(["Object"]) || ir.inventory.class_for_path(["Reference"])
        reject_frame(ir, path, allocation, "implicit base class may observe allocation")
      end
      own = 0_u64
      ir.each_allocation do |site, klass|
        entry = classes[klass.type_key]
        layout = entry.layout
        if klass.methods.any?(&.name.==("finalize"))
          reject_frame(ir, path, site, "a finalizer may observe object lifetime")
        end
        unless entry.klass.same?(klass) && layout.alignment_bytes > 0 && 8_u32 % layout.alignment_bytes == 0 && layout.size_bytes > 0
          reject_frame(ir, path, site, "object layout lacks a supported stack alignment")
        end
        if layout.size_bytes > MAIN_STACK_LIMIT - own
          reject_frame(ir, path, site, "object storage exceeds #{MAIN_STACK_LIMIT} bytes in one invocation")
        end
        own += (layout.size_bytes + 7_u64) & ~7_u64
      end

      nested = 0_u64
      deepest = nil.as(ProjectNativeInstanceMethod?)
      ir.operations.each do |op|
        if factory = op.factory_call
          reject_frame(ir, path + [factory.target.method], factory.target.allocation || op,
            "fresh object escapes the callee through a factory result")
        end
        next unless call = op.scalar_call
        # A sealed projection can only read a reference field. Keep the
        # individual getter proofs in the catalog, including repeated links.
        call.projection.try(&.each { |step| prove_frame(step.target.method, methods, classes, frames, path) })
        target = call.target.method
        child = prove_frame(target, methods, classes, frames, path)
        next if child.peak_bytes <= nested
        deepest = target
        nested = child.peak_bytes
        if own > MAIN_STACK_LIMIT - nested
          chain = path + [target]
          while next_method = frames[chain.last].deepest
            chain << next_method
          end
          reject_frame(ir, chain, methods[chain.last].allocation.not_nil!,
            "live object storage exceeds #{MAIN_STACK_LIMIT} bytes along this call path")
        end
      end
      # Replay the existing private graph proof. In particular a field store
      # can target a fresh object only, never the receiver or a borrowed input.
      unless allocating_method_bytes(ir, classes, methods, FactoryMethods.new) == own
        reject_frame(ir, path, allocation, "cannot confine the object graph to this invocation")
      end
      path.pop
      frames[method] = MethodFrame.new(own, own + nested, deepest)
    end

    private def self.reject_frame(
      ir : ProjectNativeInstanceMethodIR,
      path : Array(ProjectNativeInstanceMethod),
      site : ProjectNativeInstanceIROperation,
      reason : String,
    ) : NoReturn
      names = path.join(" -> ") { |method| "#{method.owner.qualified_name}##{method.name}" }
      span = ir.inventory.bridge.hir_snapshot.resolve(site.source).span
      raise NativeInstanceContractError.new("cannot prove no alloc for #{names}: #{reason}", span)
    end
  end
end
