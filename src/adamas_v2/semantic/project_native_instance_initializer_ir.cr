require "./project_native_instance_inventory"

module AdamasV2
  class ProjectNativeInstanceInitializerFormal
    getter value_id : Int32
    getter value_type : ProjectNativeInstanceValueType
    getter parameter : ProjectNativeInstanceParameter?

    private def initialize(@value_id : Int32, @value_type : ProjectNativeInstanceValueType, @parameter : ProjectNativeInstanceParameter?)
    end

    protected def self.issue(value_id : Int32, value_type : ProjectNativeInstanceValueType, parameter : ProjectNativeInstanceParameter?) : ProjectNativeInstanceInitializerFormal
      new(value_id, value_type, parameter)
    end
  end

  # A source-authorized field initialization from an ivar parameter, self, or
  # the zero fill of an inline array.
  class ProjectNativeInstanceFieldWrite
    # The value id of a zero fill. It names no formal.
    ZERO_FILL = -1

    getter receiver_id : Int32
    getter value_id : Int32
    getter field : ProjectNativeInstanceField
    getter source : ProjectHirNodeHandle

    private def initialize(@receiver_id : Int32, @value_id : Int32, @field : ProjectNativeInstanceField, @source : ProjectHirNodeHandle)
    end

    protected def self.issue(receiver_id : Int32, value_id : Int32, field : ProjectNativeInstanceField, source : ProjectHirNodeHandle) : ProjectNativeInstanceFieldWrite
      new(receiver_id, value_id, field, source)
    end

    def zero_fill? : Bool
      @value_id == ZERO_FILL
    end
  end

  class ProjectNativeInstanceInitializerIR
    getter inventory : ProjectNativeInstanceInventory
    getter klass : ProjectNativeInstanceClass
    getter method : ProjectNativeInstanceMethod
    @formals : Array(ProjectNativeInstanceInitializerFormal)
    @field_writes : Array(ProjectNativeInstanceFieldWrite)

    private def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @klass : ProjectNativeInstanceClass,
      @method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceInitializerFormal),
      field_writes : Array(ProjectNativeInstanceFieldWrite),
    )
      @formals = formals.dup
      @field_writes = field_writes.dup
      validate!
    end

    protected def self.issue(
      inventory : ProjectNativeInstanceInventory,
      klass : ProjectNativeInstanceClass,
      method : ProjectNativeInstanceMethod,
      formals : Array(ProjectNativeInstanceInitializerFormal),
      field_writes : Array(ProjectNativeInstanceFieldWrite),
    ) : ProjectNativeInstanceInitializerIR
      new(inventory, klass, method, formals, field_writes)
    end

    def formals : Array(ProjectNativeInstanceInitializerFormal)
      @formals.dup
    end

    def field_writes : Array(ProjectNativeInstanceFieldWrite)
      @field_writes.dup
    end

    private def validate! : Nil
      @inventory.authenticate_type!(@klass.type_key)
      raise ArgumentError.new("initializer class is not the exact inventory class") unless @inventory.class_for_path(@klass.type_key.qualified_path, @klass.type_key.kind).try(&.declaration.source_ref) == @klass.declaration.source_ref
      selected = @inventory.resolve_method(@klass.type_key, "initialize", @method.parameters.size)
      raise ArgumentError.new("initializer is not the exact inventory method") unless selected && selected.not_nil!.declaration.source_ref == @method.declaration.source_ref &&
                                                                                      selected.not_nil!.signature.source_ref == @method.signature.source_ref &&
                                                                                      selected.not_nil!.body.source_ref == @method.body.source_ref
      raise ArgumentError.new("initializer must return NoValue") unless @method.name == "initialize" && @method.result_type.kind.no_value?
      raise ArgumentError.new("initializer IR requires receiver and every source parameter") unless @formals.size == @method.parameters.size + 1
      origin = @inventory.bridge.source_origins.origin_for(@method.body.source_ref.unit_key) ||
               raise ArgumentError.new("initializer source is outside the sealed closure")
      body = @inventory.bridge.hir_snapshot.resolve(@method.body)
      self_write = ProjectNativeInstanceInitializerSource.self_write(origin, body)
      arrays = ProjectNativeInstanceArraySource.writes(origin, body) || [] of ProjectNativeInstanceArrayWrite
      unless body.kind.method_body? && (body.children.empty? || self_write || !arrays.empty?)
        raise ArgumentError.new("initializer body permits only a single direct self write or array fields")
      end
      raise ArgumentError.new("initializer requires at least one field write") if @field_writes.empty?
      expected_count = @method.parameters.size + (self_write ? 1 : 0) + arrays.size
      raise ArgumentError.new("initializer field-write count differs from source") unless @field_writes.size == expected_count

      receiver = @formals.first
      raise ArgumentError.new("initializer receiver formal id must be zero") unless receiver.value_id == 0
      raise ArgumentError.new("initializer receiver cannot bind a source parameter") unless receiver.parameter.nil?
      raise ArgumentError.new("initializer receiver type differs from exact owner") unless receiver.value_type.same_type?(ProjectNativeInstanceValueType.reference(@klass.type_key))

      receiver_type = receiver.value_type
      @method.parameters.each_with_index do |parameter, index|
        unless parameter.instance_variable
          raise ArgumentError.new("initializer profile admits only source ivar parameters")
        end
        formal = @formals[index + 1]
        raise ArgumentError.new("initializer parameter formal ids must match their SSA positions") unless formal.value_id == index + 1
        bound = formal.parameter || raise ArgumentError.new("initializer parameter formal is unbound")
        unless bound.syntax.source_ref == parameter.syntax.source_ref && bound.name == parameter.name &&
               bound.value_type.same_type?(parameter.value_type) && bound.instance_variable &&
               formal.value_type.same_type?(parameter.value_type)
          raise ArgumentError.new("initializer formal differs from exact ivar parameter source")
        end
        @inventory.bridge.hir_snapshot.resolve(bound.syntax)

        field = @inventory.resolve_field(@klass.type_key, parameter.name) ||
                raise ArgumentError.new("initializer parameter has no field on the exact owner")
        write = @field_writes[index]
        write_field = write.field
        selected_field = @inventory.resolve_field(@klass.type_key, write_field.name)
        unless write.receiver_id == 0 && write.value_id == index + 1 &&
               write_field.owner.same_type?(@klass.type_key) && selected_field &&
               selected_field.not_nil!.declaration.source_ref == field.declaration.source_ref &&
               selected_field.not_nil!.index == field.index && selected_field.not_nil!.value_type.same_type?(field.value_type) &&
               write_field.declaration.source_ref == field.declaration.source_ref &&
               write_field.index == field.index && write_field.value_type.same_type?(field.value_type) &&
               write.source.source_ref == parameter.syntax.source_ref
          raise ArgumentError.new("initializer write does not bind the exact field, receiver, parameter, and source")
        end
        unless field.name == parameter.name && field.value_type.same_type?(parameter.value_type)
          raise ArgumentError.new("initializer write type differs from its exact field declaration")
        end
        @inventory.bridge.hir_snapshot.resolve(write.source)
      end

      if self_write
        statement, target = self_write
        write = @field_writes.last
        field = write.field
        name = target.name.not_nil![1..]
        selected = @inventory.resolve_field(@klass.type_key, name)
        source = @inventory.bridge.hir_snapshot.handle(origin.unit_key, origin.tree, statement.ref)
        declaration = @inventory.bridge.hir_snapshot.handle(origin.unit_key, origin.tree, target.ref)
        unless write.receiver_id == 0 && write.value_id == 0 &&
               write.source.source_ref == source.source_ref &&
               field.owner.same_type?(@klass.type_key) && field.name == name &&
               field.declaration.source_ref == declaration.source_ref &&
               field.value_type.same_type?(receiver_type) && selected && field.same?(selected)
          raise ArgumentError.new("initializer self write differs from exact source field and receiver")
        end
        @inventory.bridge.hir_snapshot.resolve(write.source)
      end
      arrays.each_with_index { |array, index| validate_array_write!(origin, array, @field_writes[@method.parameters.size + index]) }
      raise ArgumentError.new("initializer receiver lost its reference type") unless receiver_type.kind.reference?
    end

    private def validate_array_write!(origin : ProjectSourceOrigin, array : ProjectNativeInstanceArrayWrite, write : ProjectNativeInstanceFieldWrite) : Nil
      snapshot = @inventory.bridge.hir_snapshot
      field = write.field
      selected = @inventory.resolve_field(@klass.type_key, array.field_name)
      unless write.receiver_id == 0 && write.zero_fill? && selected && field.same?(selected) &&
             field.owner.same_type?(@klass.type_key) &&
             field.value_type.same_type?(ProjectNativeInstanceValueType.int32_array(array.length)) &&
             field.declaration.source_ref == snapshot.handle(origin.unit_key, origin.tree, array.target.ref).source_ref &&
             write.source.source_ref == snapshot.handle(origin.unit_key, origin.tree, array.statement.ref).source_ref
        raise ArgumentError.new("initializer array write differs from exact source field and length")
      end
      snapshot.resolve(write.source)
    end
  end

  abstract class ProjectNativeInstanceInitializerBuildResult
  end

  class ProjectNativeInstanceInitializerBuilt < ProjectNativeInstanceInitializerBuildResult
    getter ir : ProjectNativeInstanceInitializerIR

    def initialize(@ir : ProjectNativeInstanceInitializerIR)
    end
  end

  class ProjectNativeInstanceInitializerRejected < ProjectNativeInstanceInitializerBuildResult
    getter code : String
    getter message : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, @message : String, @source : ProjectHirNodeHandle? = nil)
    end
  end

  private class ProjectNativeInstanceInitializerRefusal < Exception
    getter code : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, message : String, @source : ProjectHirNodeHandle? = nil)
      super(message)
    end
  end

  class ProjectNativeInstanceInitializerLowerer
    def self.lower(
      inventory : ProjectNativeInstanceInventory,
      klass : ProjectNativeInstanceClass,
    ) : ProjectNativeInstanceInitializerBuildResult
      begin
        inventory.authenticate_type!(klass.type_key)
      rescue ArgumentError
        return ProjectNativeInstanceInitializerRejected.new("ForeignClass", "initializer class belongs to another inventory")
      end
      selected_class = inventory.class_for_path(klass.type_key.qualified_path, klass.type_key.kind)
      unless selected_class && selected_class.not_nil!.declaration.source_ref == klass.declaration.source_ref
        return ProjectNativeInstanceInitializerRejected.new("ForeignClass", "initializer class is not from this exact inventory")
      end
      initializers = klass.methods.select { |method| method.name == "initialize" }
      if initializers.empty?
        raise ProjectNativeInstanceInitializerRefusal.new("MissingInitializer", "class has no exact initialize method", klass.declaration)
      end
      if initializers.size != 1
        raise ProjectNativeInstanceInitializerRefusal.new(
          "MultipleInitializersUnsupported",
          "initializer lowering requires one exact initialize definition and arity",
          initializers[1].declaration,
        )
      end
      initializer = initializers.first
      unless initializer.not_nil!.parameters.all?(&.instance_variable)
        raise ProjectNativeInstanceInitializerRefusal.new("UnsupportedInitializerParameters", "initializer requires only ivar parameters in this profile", initializer.not_nil!.declaration)
      end
      origin = inventory.bridge.source_origins.origin_for(initializer.not_nil!.body.source_ref.unit_key) ||
               raise ProjectNativeInstanceInitializerRefusal.new("MissingInitializerOrigin", "initializer source is outside the sealed closure", initializer.not_nil!.body)
      body = inventory.bridge.hir_snapshot.resolve(initializer.not_nil!.body)
      self_write = ProjectNativeInstanceInitializerSource.self_write(origin, body)
      arrays = ProjectNativeInstanceArraySource.writes(origin, body) || [] of ProjectNativeInstanceArrayWrite
      unless body.children.empty? || self_write || !arrays.empty?
        raise ProjectNativeInstanceInitializerRefusal.new(
          "EmptyInitializerRequired",
          "initializer body permits only a single direct self write, or fields of the form StaticArray(::Int32, N).new(0) with N from 1 to #{ProjectNativeInstanceArraySource::MAX_LENGTH}",
          initializer.not_nil!.body,
        )
      end
      if initializer.not_nil!.parameters.empty? && !self_write && arrays.empty?
        raise ProjectNativeInstanceInitializerRefusal.new("UnsupportedInitializerParameters", "initializer must initialize at least one field", initializer.not_nil!.body)
      end

      formals = [ProjectNativeInstanceInitializerFormal.issue(0, ProjectNativeInstanceValueType.reference(klass.type_key), nil)]
      writes = [] of ProjectNativeInstanceFieldWrite
      initializer.not_nil!.parameters.each_with_index do |parameter, index|
        field = inventory.resolve_field(klass.type_key, parameter.name) ||
                raise ProjectNativeInstanceInitializerRefusal.new("UnknownInitializerField", "ivar parameter has no field on its exact owner", parameter.syntax)
        raise ProjectNativeInstanceInitializerRefusal.new("InitializerFieldTypeMismatch", "ivar parameter type differs from its exact field", parameter.syntax) unless field.value_type.same_type?(parameter.value_type)
        value_id = index + 1
        formals << ProjectNativeInstanceInitializerFormal.issue(value_id, parameter.value_type, parameter)
        writes << ProjectNativeInstanceFieldWrite.issue(0, value_id, field, parameter.syntax)
      end
      if self_write
        statement, target = self_write
        name = target.name.not_nil![1..]
        field = inventory.resolve_field(klass.type_key, name) ||
                raise ProjectNativeInstanceInitializerRefusal.new("UnknownInitializerField", "self write has no exact field", initializer.not_nil!.body)
        unless field.value_type.same_type?(ProjectNativeInstanceValueType.reference(klass.type_key))
          raise ProjectNativeInstanceInitializerRefusal.new("InitializerFieldTypeMismatch", "self write type differs from its exact field", initializer.not_nil!.body)
        end
        source = inventory.bridge.hir_snapshot.handle(origin.unit_key, origin.tree, statement.ref)
        writes << ProjectNativeInstanceFieldWrite.issue(0, 0, field, source)
      end
      arrays.each do |array|
        field = inventory.resolve_field(klass.type_key, array.field_name) ||
                raise ProjectNativeInstanceInitializerRefusal.new("UnknownInitializerField", "array write has no exact field", initializer.not_nil!.body)
        unless field.value_type.same_type?(ProjectNativeInstanceValueType.int32_array(array.length))
          raise ProjectNativeInstanceInitializerRefusal.new("InitializerFieldTypeMismatch", "array write type differs from its exact field", initializer.not_nil!.body)
        end
        source = inventory.bridge.hir_snapshot.handle(origin.unit_key, origin.tree, array.statement.ref)
        writes << ProjectNativeInstanceFieldWrite.issue(0, ProjectNativeInstanceFieldWrite::ZERO_FILL, field, source)
      end
      ir = ProjectNativeInstanceInitializerIR.issue(inventory, klass, initializer.not_nil!, formals, writes)
      ProjectNativeInstanceInitializerBuilt.new(ir)
    rescue ex : ProjectNativeInstanceInitializerRefusal
      ProjectNativeInstanceInitializerRejected.new(ex.code, ex.message.not_nil!, ex.source)
    rescue ex : ArgumentError | IndexError | OverflowError
      ProjectNativeInstanceInitializerRejected.new("InvalidInitializer", "initializer IR failed source or type validation")
    end
  end
end
