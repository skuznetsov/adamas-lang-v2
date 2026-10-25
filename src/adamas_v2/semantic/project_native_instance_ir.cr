require "./project_native_instance_inventory"
require "../native/project_native_core_bindings"

module AdamasV2
  enum ProjectNativeInstanceIROperationKind
    FieldRead
    CheckedAddInt32
    WrappingAddInt32
    ReturnValue
    WrappingSubtractInt32
  end

  # Formal IDs are stable within one method IR: receiver is ID 0, then
  # explicit source parameters in declaration order.
  class ProjectNativeInstanceIRFormal
    getter value_id : Int32
    getter value_type : ProjectNativeInstanceValueType
    getter parameter : ProjectNativeInstanceParameter?

    protected def initialize(@value_id : Int32, @value_type : ProjectNativeInstanceValueType, @parameter : ProjectNativeInstanceParameter?)
    end

    protected def self.issue(value_id : Int32, value_type : ProjectNativeInstanceValueType, parameter : ProjectNativeInstanceParameter?) : ProjectNativeInstanceIRFormal
      new(value_id, value_type, parameter)
    end
  end

  class ProjectNativeInstanceIROperation
    getter kind : ProjectNativeInstanceIROperationKind
    getter result_id : Int32?
    getter receiver_id : Int32?
    getter left_id : Int32?
    getter right_id : Int32?
    getter field : ProjectNativeInstanceField?
    getter core_binding : ProjectNativeCoreBinding?
    getter source : ProjectHirNodeHandle

    protected def initialize(
      @kind : ProjectNativeInstanceIROperationKind,
      @result_id : Int32?,
      @receiver_id : Int32?,
      @left_id : Int32?,
      @right_id : Int32?,
      @field : ProjectNativeInstanceField?,
      @core_binding : ProjectNativeCoreBinding?,
      @source : ProjectHirNodeHandle,
    )
    end

    protected def self.field_read(result_id : Int32, field : ProjectNativeInstanceField, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::FieldRead, result_id, 0, nil, nil, field, nil, source)
    end

    protected def self.binary_int32(result_id : Int32, left_id : Int32, right_id : Int32, binding : ProjectNativeCoreBinding, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      kind = case binding.operation
             when .int32_checked_add?
               ProjectNativeInstanceIROperationKind::CheckedAddInt32
             when .int32_wrapping_add?
               ProjectNativeInstanceIROperationKind::WrappingAddInt32
             when .int32_wrapping_subtract?
               ProjectNativeInstanceIROperationKind::WrappingSubtractInt32
             else
               raise ArgumentError.new("integer operation has no supported native instance binding")
             end
      new(kind, result_id, nil, left_id, right_id, nil, binding, source)
    end

    protected def self.return_value(value_id : Int32, source : ProjectHirNodeHandle) : ProjectNativeInstanceIROperation
      new(ProjectNativeInstanceIROperationKind::ReturnValue, nil, nil, value_id, nil, nil, nil, source)
    end
  end

  class ProjectNativeInstanceMethodIR
    getter inventory : ProjectNativeInstanceInventory
    getter method : ProjectNativeInstanceMethod
    @formals : Array(ProjectNativeInstanceIRFormal)
    @operations : Array(ProjectNativeInstanceIROperation)

    private def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceIRFormal),
      operations : Array(ProjectNativeInstanceIROperation),
    )
      @formals = formals.dup
      @operations = operations.dup
      validate!
    end

    protected def self.issue(
      inventory : ProjectNativeInstanceInventory,
      method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceIRFormal),
      operations : Array(ProjectNativeInstanceIROperation),
    ) : ProjectNativeInstanceMethodIR
      new(inventory, method, formals, operations)
    end

    def formals : Array(ProjectNativeInstanceIRFormal)
      @formals.dup
    end

    def operations : Array(ProjectNativeInstanceIROperation)
      @operations.dup
    end

    private def validate! : Nil
      @inventory.authenticate_type!(@method.owner)
      selected = @inventory.resolve_method(@method.owner, @method.name, @method.parameters.size)
      unless selected && selected.not_nil!.declaration.source_ref == @method.declaration.source_ref &&
             selected.not_nil!.signature.source_ref == @method.signature.source_ref &&
             selected.not_nil!.body.source_ref == @method.body.source_ref
        raise ArgumentError.new("instance IR method is not the exact inventory binding")
      end
      snapshot = @inventory.bridge.hir_snapshot
      raise ArgumentError.new("instance IR profile requires one Int32 parameter and result") unless @method.result_type.kind.int32? && @method.parameters.size == 1 &&
                                                                                                    @method.parameters.first.value_type.kind.int32? && !@method.parameters.first.instance_variable
      raise ArgumentError.new("instance IR requires receiver and one explicit parameter") unless @formals.size == 2

      receiver = @formals[0]
      parameter_formal = @formals[1]
      parameter = @method.parameters.first
      raise ArgumentError.new("receiver formal id must be zero") unless receiver.value_id == 0
      raise ArgumentError.new("receiver formal cannot bind a source parameter") unless receiver.parameter.nil?
      raise ArgumentError.new("receiver formal type differs from exact owner") unless receiver.value_type.same_type?(ProjectNativeInstanceValueType.reference(@method.owner))
      raise ArgumentError.new("parameter formal id must be one") unless parameter_formal.value_id == 1
      bound_parameter = parameter_formal.parameter || raise ArgumentError.new("parameter formal has no source binding")
      unless bound_parameter.syntax.source_ref == parameter.syntax.source_ref &&
             bound_parameter.name == parameter.name &&
             bound_parameter.instance_variable == parameter.instance_variable &&
             bound_parameter.value_type.same_type?(parameter.value_type) &&
             parameter_formal.value_type.same_type?(parameter.value_type)
        raise ArgumentError.new("parameter formal differs from exact source parameter")
      end
      snapshot.resolve(bound_parameter.syntax)

      field_source, addition_source = source_operation_handles!(snapshot, parameter)
      raise ArgumentError.new("instance IR requires exact field, addition, and return operations") unless @operations.size == 3
      field_read, addition, return_value = @operations
      field_node = snapshot.resolve(field_read.source)
      field = field_read.field || raise ArgumentError.new("field read has no exact field owner")
      raise ArgumentError.new("field read owner differs from receiver") unless field.owner.same_type?(@method.owner)
      selected_field = @inventory.resolve_field(@method.owner, field.name)
      unless selected_field && selected_field.not_nil!.declaration.source_ref == field.declaration.source_ref &&
             selected_field.not_nil!.index == field.index && selected_field.not_nil!.carrier == field.carrier
        raise ArgumentError.new("field read does not use the exact inventory field binding")
      end
      unless field_read.kind.field_read? && field_read.result_id == 2 && field_read.receiver_id == 0 &&
             field_read.left_id.nil? && field_read.right_id.nil? && field_read.core_binding.nil? && field_node.kind.instance_variable? &&
             field_node.name == "@#{field.name}" && field_read.source.source_ref == field_source.source_ref
        raise ArgumentError.new("field read is not the exact source read from the physical receiver")
      end

      addition_node = snapshot.resolve(addition.source)
      binding = addition.core_binding || raise ArgumentError.new("integer addition has no authenticated core binding")
      binding_valid = case binding.operation
                      when .int32_checked_add?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32CheckedAdd) &&
                          addition.kind.checked_add_int32? && addition_node.name == "+"
                      when .int32_wrapping_add?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingAdd) &&
                          addition.kind.wrapping_add_int32? && addition_node.name == "&+"
                      when .int32_wrapping_subtract?
                        binding.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::Int32WrappingSubtract) &&
                          addition.kind.wrapping_subtract_int32? && addition_node.name == "&-"
                      else
                        false
                      end
      unless binding_valid && addition.result_id == 3 && addition.receiver_id.nil? &&
             addition.field.nil? && addition.left_id == 2 && addition.right_id == 1 &&
             addition_node.kind.call? && addition_node.call_form.try(&.operator?) == true && addition_node.children.size == 2 &&
             addition.source.source_ref == addition_source.source_ref
        raise ArgumentError.new("integer add operands, operation, or source do not match the exact authenticated binding")
      end

      return_node = snapshot.resolve(return_value.source)
      unless return_value.kind.return_value? && return_value.result_id.nil? && return_value.receiver_id.nil? &&
             return_value.left_id == 3 && return_value.right_id.nil? && return_value.field.nil? && return_value.core_binding.nil? &&
             return_node.kind.method_body? && return_value.source.source_ref == @method.body.source_ref
        raise ArgumentError.new("return is not the exact terminal method-body result")
      end

      values = Array(ProjectNativeInstanceValueType?).new(2, nil)
      values[0] = receiver.value_type
      values[1] = parameter_formal.value_type
      install_result!(values, field_read.result_id, field.value_type)
      left = value_type!(values, addition.left_id)
      right = value_type!(values, addition.right_id)
      unless left.kind.int32? && right.kind.int32?
        raise ArgumentError.new("integer add operands must both be Int32")
      end
      install_result!(values, addition.result_id, ProjectNativeInstanceValueType.int32)
      returned = value_type!(values, return_value.left_id)
      raise ArgumentError.new("return type differs from method result") unless returned.same_type?(@method.result_type)
    end

    private def source_operation_handles!(
      snapshot : ProjectHirSourceSnapshot,
      parameter : ProjectNativeInstanceParameter,
    ) : Tuple(ProjectHirNodeHandle, ProjectHirNodeHandle)
      body = snapshot.resolve(@method.body)
      unless body.kind.method_body? && body.children.size == 1
        raise ArgumentError.new("method body no longer has the exact supported shape")
      end
      origin = @inventory.bridge.source_origins.origin_for(@method.body.source_ref.unit_key) ||
               raise ArgumentError.new("method body is outside the sealed source closure")
      expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(body.children.first)))
      if expression.kind.expressions? && expression.children.size == 1
        expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(expression.children.first)))
      end
      unless expression.kind.call? && {"+", "&+", "&-"}.includes?(expression.name) &&
             expression.call_form.try(&.operator?) == true && expression.children.size == 2
        raise ArgumentError.new("method body is not one exact supported binary Int32 operator")
      end
      left = origin.tree.resolve(expression.children.first)
      right = origin.tree.resolve(expression.children.last)
      field_name = left.name || raise ArgumentError.new("method field source has no name")
      unless left.kind.instance_variable? && left.children.empty? && field_name.starts_with?('@') &&
             right.kind.var? && right.name == parameter.name
        raise ArgumentError.new("method operands do not bind one field and the exact source parameter")
      end
      field = @inventory.resolve_field(@method.owner, field_name[1..]) ||
              raise ArgumentError.new("method field read does not resolve on exact owner")
      unless field.value_type.kind.int32?
        raise ArgumentError.new("method field is outside the Int32 instance profile")
      end
      {
        @inventory.bridge.to_hir(origin.ref(left.ref)),
        @inventory.bridge.to_hir(origin.ref(expression.ref)),
      }
    end

    private def install_result!(
      values : Array(ProjectNativeInstanceValueType?),
      result_id : Int32?,
      type : ProjectNativeInstanceValueType,
    ) : Nil
      id = result_id || raise ArgumentError.new("value operation has no result id")
      raise ArgumentError.new("instance IR value ids must be nonnegative and in SSA order") unless id >= 0 && id == values.size
      values << type
    end

    private def value_type!(values : Array(ProjectNativeInstanceValueType?), id : Int32?) : ProjectNativeInstanceValueType
      index = id || raise ArgumentError.new("instance IR operand is missing")
      raise ArgumentError.new("instance IR operand id cannot be negative") if index < 0
      values[index]? || raise ArgumentError.new("instance IR operand is not defined before use")
    end
  end

  abstract class ProjectNativeInstanceIRBuildResult
  end

  class ProjectNativeInstanceIRBuilt < ProjectNativeInstanceIRBuildResult
    getter ir : ProjectNativeInstanceMethodIR

    def initialize(@ir : ProjectNativeInstanceMethodIR)
    end
  end

  class ProjectNativeInstanceIRRejected < ProjectNativeInstanceIRBuildResult
    getter code : String
    getter message : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, @message : String, @source : ProjectHirNodeHandle? = nil)
    end
  end

  private class ProjectNativeInstanceIRRefusal < Exception
    getter code : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, message : String, @source : ProjectHirNodeHandle? = nil)
      super(message)
    end
  end

  # First lowering accepts only the exact body `@field + one_explicit_Int32`
  # with an Int32 result. It reads the original whole-method AST and records
  # the physical receiver as an SSA formal; no helper fragment or host object
  # stands in for the source-defined type.
  class ProjectNativeInstanceMethodLowerer
    def self.lower(
      inventory : ProjectNativeInstanceInventory,
      method : ProjectNativeInstanceMethod,
      core_bindings : ProjectNativeCoreBindingSet? = nil,
    ) : ProjectNativeInstanceIRBuildResult
      begin
        inventory.authenticate_type!(method.owner)
      rescue ArgumentError
        return ProjectNativeInstanceIRRejected.new("ForeignMethod", "instance method owner belongs to another inventory")
      end
      selected = inventory.resolve_method(method.owner, method.name, method.parameters.size)
      unless selected && selected.not_nil!.declaration.source_ref == method.declaration.source_ref
        return ProjectNativeInstanceIRRejected.new("ForeignMethod", "instance method is not from this exact inventory")
      end
      builder = ProjectNativeInstanceMethodLowering.new(inventory, selected.not_nil!, core_bindings)
      ProjectNativeInstanceIRBuilt.new(builder.build)
    rescue ex : ProjectNativeInstanceIRRefusal
      ProjectNativeInstanceIRRejected.new(ex.code, ex.message.not_nil!, ex.source)
    rescue ex : ArgumentError | IndexError | OverflowError
      ProjectNativeInstanceIRRejected.new("InvalidInstanceMethod", "instance method IR failed source or type validation")
    end
  end

  private class ProjectNativeInstanceMethodLowering
    def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @method : ProjectNativeInstanceMethod,
      @core_bindings : ProjectNativeCoreBindingSet?,
    )
    end

    def build : ProjectNativeInstanceMethodIR
      unless @method.name != "initialize" && @method.result_type.kind.int32? && @method.parameters.size == 1 &&
             @method.parameters.first.value_type.kind.int32? && !@method.parameters.first.instance_variable
        raise refusal("UnsupportedInstanceMethodSignature", "method profile requires one explicit Int32 parameter and Int32 result", @method.declaration)
      end
      snapshot = @inventory.bridge.hir_snapshot
      origin = @inventory.bridge.source_origins.origin_for(@method.body.source_ref.unit_key) ||
               raise refusal("MissingMethodOrigin", "method body source unit is outside the sealed closure")
      body = snapshot.resolve(@method.body)
      unless body.kind.method_body? && body.children.size == 1
        raise refusal("UnsupportedInstanceMethodBody", "method body must contain one direct expression", @method.body)
      end
      expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(body.children.first)))
      if expression.kind.expressions? && expression.children.size == 1
        expression = snapshot.resolve(@inventory.bridge.to_hir(origin.ref(expression.children.first)))
      end
      unless expression.kind.call? && {"+", "&+", "&-"}.includes?(expression.name) && expression.call_form.try(&.operator?) == true && expression.children.size == 2
        raise refusal("UnsupportedInstanceMethodExpression", "method expression must be an exact supported binary Int32 operator", @inventory.bridge.to_hir(origin.ref(expression.ref)))
      end

      left = origin.tree.resolve(expression.children.first)
      right = origin.tree.resolve(expression.children.last)
      field_name = left.name
      unless left.kind.instance_variable? && left.children.empty? && field_name && field_name.starts_with?('@')
        raise refusal("UnsupportedInstanceFieldRead", "operator left operand must be one direct instance-field read", @inventory.bridge.to_hir(origin.ref(left.ref)))
      end
      field = @inventory.resolve_field(@method.owner, field_name.not_nil![1..]) ||
              raise refusal("UnknownInstanceField", "instance field read does not resolve on the exact receiver type", @inventory.bridge.to_hir(origin.ref(left.ref)))
      unless field.value_type.kind.int32?
        raise refusal("InvalidInstanceFieldReadType", "first arithmetic profile requires an Int32 field", @inventory.bridge.to_hir(origin.ref(left.ref)))
      end
      parameter = @method.parameters.first
      unless right.kind.var? && right.name == parameter.name
        raise refusal("UnresolvedInstanceMethodParameter", "operator right operand must name the sole explicit parameter", @inventory.bridge.to_hir(origin.ref(right.ref)))
      end

      core_binding = case expression.name
                     when "+"
                       @core_bindings.try(&.checked_int32_add_for(@inventory))
                     when "&+"
                       @core_bindings.try(&.wrapping_int32_add_for(@inventory))
                     when "&-"
                       @core_bindings.try(&.wrapping_int32_subtract_for(@inventory))
                     else
                       nil
                     end
      unless core_binding
        raise refusal(
          "UnresolvedOperatorBinding",
          "operator spelling and scalar annotations do not prove the selected pinned Int32 operation",
          @inventory.bridge.to_hir(origin.ref(expression.ref)),
        )
      end

      formals = [
        ProjectNativeInstanceIRFormal.issue(0, ProjectNativeInstanceValueType.reference(@method.owner), nil),
        ProjectNativeInstanceIRFormal.issue(1, parameter.value_type, parameter),
      ]
      left_handle = @inventory.bridge.to_hir(origin.ref(left.ref))
      expression_handle = @inventory.bridge.to_hir(origin.ref(expression.ref))
      body_handle = @method.body
      operations = [
        ProjectNativeInstanceIROperation.field_read(2, field, left_handle),
        ProjectNativeInstanceIROperation.binary_int32(3, 2, 1, core_binding, expression_handle),
        ProjectNativeInstanceIROperation.return_value(3, body_handle),
      ]
      ProjectNativeInstanceMethodIR.issue(@inventory, @method, formals, operations)
    end

    private def refusal(code : String, message : String, source : ProjectHirNodeHandle? = nil) : ProjectNativeInstanceIRRefusal
      ProjectNativeInstanceIRRefusal.new(code, message, source)
    end
  end
end
