require "./project_hir_native_source_bridge"
require "../semantic/project_native_instance_inventory"
require "../compiler/pinned_crystal_source_environment"

module AdamasV2
  enum ProjectNativeCoreBindingOperation
    Int32CheckedAdd
    Int32WrappingAdd
    RootFreePutsDefinition
    Int32WrappingSubtract
    Int32GreaterThan
    Int32ArrayRead
    Int32ArrayWrite
    Int32LessThan
    Int32LessOrEqual
    Int32GreaterOrEqual
    Int32Equal
    Int32NotEqual
    Int32CheckedSubtract
    Int32CheckedMultiply
    Int32WrappingMultiply
    Int32FloorDivide
    Int32FloorModulo
    Int32BitwiseAnd
    Int32BitwiseOr
    Int32BitwiseXor
    Int32ShiftLeft
    Int32ShiftRight
    Int32Negate
    Int32Complement

    # The definition that an operator between two Int32 values selects.
    def self.for_int32_operator?(spelling : String?) : ProjectNativeCoreBindingOperation?
      case spelling
      when "+"  then Int32CheckedAdd
      when "-"  then Int32CheckedSubtract
      when "*"  then Int32CheckedMultiply
      when "&+" then Int32WrappingAdd
      when "&-" then Int32WrappingSubtract
      when "&*" then Int32WrappingMultiply
      when "//" then Int32FloorDivide
      when "%"  then Int32FloorModulo
      when "&"  then Int32BitwiseAnd
      when "|"  then Int32BitwiseOr
      when "^"  then Int32BitwiseXor
      when "<<" then Int32ShiftLeft
      when ">>" then Int32ShiftRight
      when ">"  then Int32GreaterThan
      when ">=" then Int32GreaterOrEqual
      when "<"  then Int32LessThan
      when "<=" then Int32LessOrEqual
      when "==" then Int32Equal
      when "!=" then Int32NotEqual
      end
    end

    # The definition that an operator before one Int32 value selects.
    def self.for_int32_prefix?(spelling : String?) : ProjectNativeCoreBindingOperation?
      case spelling
      when "-" then Int32Negate
      when "~" then Int32Complement
      end
    end

    def int32_prefix? : Bool
      int32_negate? || int32_complement?
    end

    def int32_shift? : Bool
      int32_shift_left? || int32_shift_right?
    end

    def int32_comparison? : Bool
      int32_greater_than? || int32_greater_or_equal? || int32_less_than? || int32_less_or_equal? || int32_equal? || int32_not_equal?
    end
  end

  enum ProjectNativeCoreEffect
    Pure
    RaisesOverflow
    WritesStdout
    RaisesIndexError
    RaisesDivisionError
  end

  enum ProjectNativeCoreOverflowLowering
    NotApplicable
    TrapUntilExceptionRuntime
  end

  # A binding is evidence for one definition in the authenticated pinned
  # profile. It is not a call-site resolution and cannot be built from a name,
  # digest, or public profile descriptor supplied by a caller.
  class ProjectNativeCoreBinding
    getter operation : ProjectNativeCoreBindingOperation
    getter effect : ProjectNativeCoreEffect
    getter overflow_lowering : ProjectNativeCoreOverflowLowering
    @semantic_signature : String
    @environment : PinnedCrystalSourceEnvironment
    @inventory : ProjectNativeInstanceInventory
    @captured_sources : Array(CapturedUnit)

    private def initialize(
      @operation : ProjectNativeCoreBindingOperation,
      @effect : ProjectNativeCoreEffect,
      @overflow_lowering : ProjectNativeCoreOverflowLowering,
      signature : String,
      @environment : PinnedCrystalSourceEnvironment,
      @inventory : ProjectNativeInstanceInventory,
      captured_sources : Array(CapturedUnit),
    )
      @semantic_signature = String.new(signature.to_slice)
      @captured_sources = captured_sources.dup
    end

    def semantic_signature : String
      String.new(@semantic_signature.to_slice)
    end

    def source_sha256 : String
      String.new(@captured_sources.first.content_sha256.to_slice)
    end

    def source_sha256s : Array(String)
      @captured_sources.map { |captured| String.new(captured.content_sha256.to_slice) }
    end

    protected def captured_sources : Array(CapturedUnit)
      @captured_sources
    end

    def profile_commit : String
      @environment.profile.crystal_commit
    end

    def authorized_for?(inventory : ProjectNativeInstanceInventory, operation : ProjectNativeCoreBindingOperation) : Bool
      return false unless @inventory.same?(inventory) && @operation == operation
      @captured_sources.all? do |captured|
        current = @environment.revalidate(captured, PinnedCrystalProfileLock::SELECTED_SOURCE_MAX_BYTES.to_i64)
        current.is_a?(PinnedRequireRevalidationSuccess)
      end
    rescue ex : ArgumentError | File::Error | IO::Error
      false
    end

    protected def self.issue(
      operation : ProjectNativeCoreBindingOperation,
      effect : ProjectNativeCoreEffect,
      overflow_lowering : ProjectNativeCoreOverflowLowering,
      signature : String,
      environment : PinnedCrystalSourceEnvironment,
      inventory : ProjectNativeInstanceInventory,
      captured_sources : Array(CapturedUnit),
    ) : ProjectNativeCoreBinding
      new(operation, effect, overflow_lowering, signature, environment, inventory, captured_sources)
    end
  end

  abstract class ProjectNativeCoreBindingBuildResult
  end

  class ProjectNativeCoreBindingsBuilt < ProjectNativeCoreBindingBuildResult
    getter bindings : ProjectNativeCoreBindingSet

    def initialize(@bindings : ProjectNativeCoreBindingSet)
    end
  end

  class ProjectNativeCoreBindingsRejected < ProjectNativeCoreBindingBuildResult
    getter code : String
    getter message : String

    def initialize(@code : String, @message : String)
    end
  end

  private class ProjectNativeCoreBindingRefusal < Exception
    getter code : String

    def initialize(@code : String, message : String)
      super(message)
    end
  end

  # Source-origin authority and project-inventory authority are distinct.
  # This set combines them only after the pinned primitive definitions were
  # captured and the user's exact sealed closure passed the shadow guards.
  class ProjectNativeCoreBindingSet
    private KERNEL_SOURCE_SHA256 = "305cdae6784e26b44c926490fbb51f0ba7492cd3de758d5aa05b258edffe5d73"

    @environment : PinnedCrystalSourceEnvironment
    @inventory : ProjectNativeInstanceInventory
    @checked_int32_add : ProjectNativeCoreBinding
    @wrapping_int32_add : ProjectNativeCoreBinding
    @wrapping_int32_subtract : ProjectNativeCoreBinding
    @int32_greater_than : ProjectNativeCoreBinding
    @root_puts_definition : ProjectNativeCoreBinding
    @int32_array : Tuple(ProjectNativeCoreBinding, ProjectNativeCoreBinding)?
    @int32_operators = {} of ProjectNativeCoreBindingOperation => ProjectNativeCoreBinding
    @int_source : CapturedUnit?

    private def initialize(
      @environment : PinnedCrystalSourceEnvironment,
      @inventory : ProjectNativeInstanceInventory,
      @checked_int32_add : ProjectNativeCoreBinding,
      @wrapping_int32_add : ProjectNativeCoreBinding,
      @wrapping_int32_subtract : ProjectNativeCoreBinding,
      @int32_greater_than : ProjectNativeCoreBinding,
      @root_puts_definition : ProjectNativeCoreBinding,
    )
      validate_publication!
    end

    def self.build(
      environment : PinnedCrystalSourceEnvironment,
      inventory : ProjectNativeInstanceInventory,
    ) : ProjectNativeCoreBindingBuildResult
      unless environment.class == PinnedCrystalSourceEnvironment && inventory.class == ProjectNativeInstanceInventory
        return ProjectNativeCoreBindingsRejected.new("InvalidCoreBindingInputs", "core binding requires exact loaded source environment and instance inventory")
      end

      begin
        validate_profile!(environment)
        validate_user_closure!(inventory.bridge.source_origins)
        primitive_definitions = capture_locked_source!(environment, "primitives.cr", 18_146_i64,
          "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf", 0_u64)
        primitive_codegen = capture_locked_source!(environment, "compiler/crystal/codegen/primitives.cr", 53_721_i64,
          "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10", 1_u64)
        kernel = capture_kernel_source!(environment)
        arithmetic_sources = [primitive_definitions, primitive_codegen]

        checked = ProjectNativeCoreBinding.issue(
          ProjectNativeCoreBindingOperation::Int32CheckedAdd,
          ProjectNativeCoreEffect::RaisesOverflow,
          ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime,
          "::Int32#+(other : ::Int32) : ::Int32",
          environment,
          inventory,
          arithmetic_sources,
        )
        wrapping = ProjectNativeCoreBinding.issue(
          ProjectNativeCoreBindingOperation::Int32WrappingAdd,
          ProjectNativeCoreEffect::Pure,
          ProjectNativeCoreOverflowLowering::NotApplicable,
          "::Int32#&+(other : ::Int32) : ::Int32",
          environment,
          inventory,
          arithmetic_sources,
        )
        wrapping_subtract = ProjectNativeCoreBinding.issue(
          ProjectNativeCoreBindingOperation::Int32WrappingSubtract,
          ProjectNativeCoreEffect::Pure,
          ProjectNativeCoreOverflowLowering::NotApplicable,
          "::Int32#&-(other : ::Int32) : ::Int32",
          environment,
          inventory,
          arithmetic_sources,
        )
        greater_than = ProjectNativeCoreBinding.issue(
          ProjectNativeCoreBindingOperation::Int32GreaterThan,
          ProjectNativeCoreEffect::Pure,
          ProjectNativeCoreOverflowLowering::NotApplicable,
          "::Int32#>(other : ::Int32) : ::Bool",
          environment,
          inventory,
          arithmetic_sources,
        )
        puts_definition = ProjectNativeCoreBinding.issue(
          ProjectNativeCoreBindingOperation::RootFreePutsDefinition,
          ProjectNativeCoreEffect::WritesStdout,
          ProjectNativeCoreOverflowLowering::NotApplicable,
          "::puts(*objects) : ::Nil; call-site specialization is unresolved",
          environment,
          inventory,
          [kernel],
        )
        ProjectNativeCoreBindingsBuilt.new(new(environment, inventory, checked, wrapping, wrapping_subtract, greater_than, puts_definition))
      rescue ex : ProjectNativeCoreBindingRefusal
        ProjectNativeCoreBindingsRejected.new(ex.code, ex.message.not_nil!)
      rescue ex : ArgumentError | IndexError | OverflowError | File::Error | IO::Error
        ProjectNativeCoreBindingsRejected.new("InvalidCoreBindingEvidence", "pinned source binding evidence could not be authenticated")
      end
    end

    # Validates the pinned root definition and the source closure's shadow
    # guards. Call-site and argument checks remain the caller's responsibility.
    def self.validate_scalar_puts!(
      environment : PinnedCrystalSourceEnvironment,
      origins : ProjectSourceOrigins,
    ) : Nil
      unless environment.class == PinnedCrystalSourceEnvironment && origins.class == ProjectSourceOrigins
        raise ArgumentError.new("scalar puts validation requires an exact loaded source environment and sealed origins")
      end

      validate_profile!(environment)
      validate_user_closure!(origins)
      capture_kernel_source!(environment)
      nil
    rescue ex : ProjectNativeCoreBindingRefusal
      raise ArgumentError.new("#{ex.code}: #{ex.message}")
    rescue ex : IndexError | OverflowError | File::Error | IO::Error
      raise ArgumentError.new("pinned scalar puts evidence could not be authenticated")
    end

    def checked_int32_add_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory)
      @checked_int32_add.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd) ? @checked_int32_add : nil
    end

    def wrapping_int32_add_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory)
      @wrapping_int32_add.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32WrappingAdd) ? @wrapping_int32_add : nil
    end

    def wrapping_int32_subtract_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory)
      @wrapping_int32_subtract.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract) ? @wrapping_int32_subtract : nil
    end

    def int32_greater_than_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      @int32_greater_than if @int32_greater_than.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32GreaterThan)
    end

    # Every arithmetic and comparison operator between two Int32 values is a
    # primitive of the two captured sources, except `//`, `%`, `<<` and `>>`.
    # The source of Int defines these four and both prefix operators with
    # primitives. The operators above keep their first binding; the others are
    # issued when a method uses them.
    def int32_operator_for(inventory : ProjectNativeInstanceInventory, spelling : String?) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory) && (operation = ProjectNativeCoreBindingOperation.for_int32_operator?(spelling))
      binding = case operation
                when .int32_checked_add?       then @checked_int32_add
                when .int32_wrapping_add?      then @wrapping_int32_add
                when .int32_wrapping_subtract? then @wrapping_int32_subtract
                when .int32_greater_than?      then @int32_greater_than
                else
                  @int32_operators[operation] ||= issue_int32_operator(operation, spelling.not_nil!)
                end
      binding if binding.authorized_for?(inventory, operation)
    rescue ProjectNativeCoreBindingRefusal | ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      nil
    end

    def int32_prefix_for(inventory : ProjectNativeInstanceInventory, spelling : String?) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory) && (operation = ProjectNativeCoreBindingOperation.for_int32_prefix?(spelling))
      binding = @int32_operators[operation] ||= issue_int32_operator(operation, spelling.not_nil!)
      binding if binding.authorized_for?(inventory, operation)
    rescue ProjectNativeCoreBindingRefusal | ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      nil
    end

    private def issue_int32_operator(operation : ProjectNativeCoreBindingOperation, spelling : String) : ProjectNativeCoreBinding
      sources = @checked_int32_add.captured_sources
      effect = ProjectNativeCoreEffect::Pure
      if operation.int32_checked_subtract? || operation.int32_checked_multiply? || operation.int32_negate? || operation.int32_shift?
        effect = ProjectNativeCoreEffect::RaisesOverflow
      elsif operation.int32_floor_divide? || operation.int32_floor_modulo?
        effect = ProjectNativeCoreEffect::RaisesDivisionError
      end
      if effect.raises_division_error? || operation.int32_prefix? || operation.int32_shift?
        int_source = @int_source ||= self.class.capture_int_source!(@environment)
        sources = [int_source] + sources
      end
      ProjectNativeCoreBinding.issue(
        operation,
        effect,
        effect.pure? ? ProjectNativeCoreOverflowLowering::NotApplicable : ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime,
        "::Int32##{spelling}(#{"other : ::Int32" unless operation.int32_prefix?}) : #{operation.int32_comparison? ? "::Bool" : "::Int32"}",
        @environment,
        @inventory,
        sources,
      )
    end

    protected def self.capture_int_source!(environment : PinnedCrystalSourceEnvironment) : CapturedUnit
      capture_locked_source!(environment, "int.cr", 76_929_i64,
        "724c2a98c24ddb251a9c05a928c5d0f387834262483badda37a496228e4416ed", 8_u64)
    end

    # This authenticates the pinned free definition only. A future call-site
    # resolver must still prove an unqualified root call and selected overload.
    def root_puts_definition_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      return nil unless @inventory.same?(inventory)
      @root_puts_definition.authorized_for?(inventory, ProjectNativeCoreBindingOperation::RootFreePutsDefinition) ? @root_puts_definition : nil
    end

    def int32_array_source_for?(inventory : ProjectNativeInstanceInventory) : Bool
      !int32_array_bindings_for(inventory).nil?
    end

    def int32_array_read_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      binding = int32_array_bindings_for(inventory).try(&.first)
      binding if binding && binding.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32ArrayRead)
    end

    def int32_array_write_for(inventory : ProjectNativeInstanceInventory) : ProjectNativeCoreBinding?
      binding = int32_array_bindings_for(inventory).try(&.last)
      binding if binding && binding.authorized_for?(inventory, ProjectNativeCoreBindingOperation::Int32ArrayWrite)
    end

    # The array fields depend on the pinned StaticArray, its zero fill, and the
    # index rule of Indexable. Programs without arrays skip these captures.
    private def int32_array_bindings_for(inventory : ProjectNativeInstanceInventory) : Tuple(ProjectNativeCoreBinding, ProjectNativeCoreBinding)?
      return nil unless @inventory.same?(inventory) && !inventory.bridge.hir_snapshot.nominal_index.root_slot_named("StaticArray")
      @int32_array ||= self.class.issue_int32_array(@environment, inventory)
    rescue ProjectNativeCoreBindingRefusal | ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      nil
    end

    protected def self.issue_int32_array(environment : PinnedCrystalSourceEnvironment, inventory : ProjectNativeInstanceInventory) : Tuple(ProjectNativeCoreBinding, ProjectNativeCoreBinding)
      static_array = capture_locked_source!(environment, "static_array.cr", 12_409_i64,
        "d5ccfb1e00ec7d2bc4aa840ed0e994b787e1499ed2f8ec7defa5a1b5e24d9344", 5_u64)
      indexable = capture_locked_source!(environment, "indexable.cr", 43_237_i64,
        "cc658c7c0be1827fbb8bf364d80ce5bce68859404c5c397db0be90fc044a47c8", 6_u64)
      mutable = capture_locked_source!(environment, "indexable/mutable.cr", 14_769_i64,
        "21e66af00153c1052dbd75f53a76dec9dac9fd8f540dfb540ad98960802c54de", 7_u64)
      read = ProjectNativeCoreBinding.issue(
        ProjectNativeCoreBindingOperation::Int32ArrayRead,
        ProjectNativeCoreEffect::RaisesIndexError,
        ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime,
        "::StaticArray(::Int32, N)#[](index : ::Int32) : ::Int32",
        environment,
        inventory,
        [static_array, indexable],
      )
      write = ProjectNativeCoreBinding.issue(
        ProjectNativeCoreBindingOperation::Int32ArrayWrite,
        ProjectNativeCoreEffect::RaisesIndexError,
        ProjectNativeCoreOverflowLowering::TrapUntilExceptionRuntime,
        "::StaticArray(::Int32, N)#[]=(index : ::Int32, value : ::Int32) : ::Int32",
        environment,
        inventory,
        [static_array, indexable, mutable],
      )
      {read, write}
    end

    # The joined-thread corridor depends on the pinned Thread definition and
    # its platform implementation. Ordinary instance programs skip these captures.
    def root_thread_source_for?(inventory : ProjectNativeInstanceInventory) : Bool
      return false unless @inventory.same?(inventory) && !inventory.bridge.hir_snapshot.nominal_index.root_slot_named("Thread")
      self.class.capture_thread_sources!(@environment)
      true
    rescue ProjectNativeCoreBindingRefusal | ArgumentError | IndexError | OverflowError | File::Error | IO::Error
      false
    end

    protected def self.capture_thread_sources!(environment : PinnedCrystalSourceEnvironment) : Nil
      capture_locked_source!(environment, "crystal/system/thread.cr", 6_630_i64,
        "f2ecb29a759e7a2b9081c1f56b56d20b044888e9f492cd2aa2ce94e4bd77ef1e", 3_u64)
      capture_locked_source!(environment, "crystal/system/unix/pthread.cr", 9_850_i64,
        "247777674f415127f4141391b5154b378ba9f1399608e5344cf0151286f32e83", 4_u64)
    end

    private def validate_publication! : Nil
      raise ArgumentError.new("core binding set lost exact source or inventory owners") unless @environment.class == PinnedCrystalSourceEnvironment && @inventory.class == ProjectNativeInstanceInventory
      raise ArgumentError.new("checked arithmetic binding is missing codegen source provenance") unless @checked_int32_add.source_sha256s == [
                                                                                                          "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf",
                                                                                                          "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10",
                                                                                                        ]
      raise ArgumentError.new("free puts binding is missing pinned kernel provenance") unless @root_puts_definition.source_sha256s == [KERNEL_SOURCE_SHA256]
      raise ArgumentError.new("checked Int32 add effect differs from pinned semantics") unless @checked_int32_add.operation.int32_checked_add? &&
                                                                                               @checked_int32_add.effect.raises_overflow? &&
                                                                                               @checked_int32_add.overflow_lowering.trap_until_exception_runtime?
      raise ArgumentError.new("wrapping Int32 add must remain distinct from checked add") unless @wrapping_int32_add.operation.int32_wrapping_add? &&
                                                                                                 @wrapping_int32_add.effect.pure? &&
                                                                                                 @wrapping_int32_add.overflow_lowering.not_applicable?
      raise ArgumentError.new("wrapping Int32 subtraction is missing codegen source provenance") unless @wrapping_int32_subtract.source_sha256s == [
                                                                                                          "62fe263764198ee4be5ca4a3f5f723686fb233ce2201212927aa911093de80cf",
                                                                                                          "a55cda18887f1354fc5279f0310fc3de63f6b64b07ecda456f822b4403d81c10",
                                                                                                        ]
      raise ArgumentError.new("wrapping Int32 subtraction must be pure and non-overflowing") unless @wrapping_int32_subtract.operation.int32_wrapping_subtract? &&
                                                                                                    @wrapping_int32_subtract.effect.pure? &&
                                                                                                    @wrapping_int32_subtract.overflow_lowering.not_applicable? &&
                                                                                                    @wrapping_int32_subtract.semantic_signature == "::Int32#&-(other : ::Int32) : ::Int32"
      unless @int32_greater_than.source_sha256s == @checked_int32_add.source_sha256s &&
             @int32_greater_than.operation.int32_greater_than? && @int32_greater_than.effect.pure? &&
             @int32_greater_than.overflow_lowering.not_applicable? &&
             @int32_greater_than.semantic_signature == "::Int32#>(other : ::Int32) : ::Bool"
        raise ArgumentError.new("signed Int32 comparison differs from pinned primitive semantics")
      end
      raise ArgumentError.new("puts binding must retain the pinned free definition") unless @root_puts_definition.operation.root_free_puts_definition? &&
                                                                                            @root_puts_definition.effect.writes_stdout? &&
                                                                                            @root_puts_definition.semantic_signature.includes?("call-site specialization is unresolved")
    end

    private def self.validate_profile!(environment : PinnedCrystalSourceEnvironment) : Nil
      profile = environment.profile
      unless profile.target == PinnedCrystalProfileLock::TARGET &&
             profile.authority_sha256 == PinnedCrystalProfileLock::AUTHORITY_SHA256 &&
             profile.crystal_version == PinnedCrystalProfileLock::CRYSTAL_VERSION &&
             profile.crystal_commit == PinnedCrystalProfileLock::CRYSTAL_COMMIT &&
             profile.crystal_path_sha256 == PinnedCrystalProfileLock::CRYSTAL_PATH_SHA256
        raise ProjectNativeCoreBindingRefusal.new("PinnedCoreProfileMismatch", "core definitions require the exact product-locked Crystal source profile")
      end
    end

    private def self.validate_user_closure!(origins : ProjectSourceOrigins) : Nil
      origins.origins.each do |origin|
        origin.tree.nodes.each do |node|
          if node.kind.macro_def? || node.kind.macro_template_begin? || node.kind.macro_template_if? || node.kind.macro_template_unless? || node.kind.macro_template_for? || node.kind.macro_expression? || node.kind.macro_output_expression? ||
             node.kind.annotation? || node.kind.annotation_def? || node.kind.type_of?
            raise ProjectNativeCoreBindingRefusal.new(
              "UnexpandedCompileTimeEffect",
              "user-source macro, annotation, and TypeOf nodes are outside the first native core-binding closure",
            )
          end
        end
        if root_free_puts_definition?(origin.tree, origin.tree.root, false)
          raise ProjectNativeCoreBindingRefusal.new(
            "RootFreePutsShadowUnsupported",
            "a user root-scope puts definition could change the pinned free-name binding",
          )
        end
      end
    end

    private def self.capture_kernel_source!(environment : PinnedCrystalSourceEnvironment) : CapturedUnit
      capture_locked_source!(environment, "kernel.cr", 21_801_i64, KERNEL_SOURCE_SHA256, 2_u64)
    end

    private def self.root_free_puts_definition?(tree : SyntaxTree, ref : NodeRef, inside_nominal : Bool) : Bool
      node = tree.resolve(ref)
      if !inside_nominal && (node.kind.method_def? || node.kind.function_def?) && node.name == "puts"
        return true
      end
      nested_nominal = inside_nominal || node.kind.class_def? || node.kind.module_def? || node.kind.enum_def?
      node.children.any? { |child| root_free_puts_definition?(tree, child, nested_nominal) }
    end

    private def self.capture_locked_source!(
      environment : PinnedCrystalSourceEnvironment,
      relative_path : String,
      expected_bytes : Int64,
      expected_sha256 : String,
      ordinal : UInt64,
    ) : CapturedUnit
      root = environment.canonical_root_for("pin-src") ||
             raise ProjectNativeCoreBindingRefusal.new("PinnedCoreSourceRootMissing", "locked pin-src root is unavailable")
      resolution_root = environment.provider_resolution_root_id("pin-src") ||
                        raise ProjectNativeCoreBindingRefusal.new("PinnedCoreProviderMissing", "locked pin-src provider is unavailable")
      entry = environment.authority_entry("pin-src", relative_path) ||
              raise ProjectNativeCoreBindingRefusal.new("PinnedCoreSourceRowMissing", "pinned core source has no locked authority row")
      unless entry.kind.file? && entry.byte_count == expected_bytes && entry.sha256 == expected_sha256
        raise ProjectNativeCoreBindingRefusal.new("PinnedCoreSourceRowMismatch", "pinned core source row differs from the reviewed source identity")
      end
      selection = PinnedRequireSelected.new(
        File.join(root, relative_path),
        "pin-src",
        resolution_root,
        environment.target,
        "native-core-binding",
        nil,
        expected_bytes,
        expected_sha256,
      )
      case result = environment.capture(selection, ordinal, PinnedCrystalProfileLock::SELECTED_SOURCE_MAX_BYTES.to_i64)
      when PinnedRequireCaptureSuccess
        result.captured
      when PinnedRequireCaptureRefusal
        raise ProjectNativeCoreBindingRefusal.new("PinnedCoreCaptureRefused", "pinned core source capture did not match its locked row")
      else
        raise ProjectNativeCoreBindingRefusal.new("PinnedCoreCaptureResultInvalid", "pinned core source capture returned an unsupported result")
      end
    end
  end
end
