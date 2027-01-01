require "./project_nominal_index"
require "./project_hir/project_hir_identity"
require "../native/project_source_origin"
require "../native/project_hir_native_source_bridge"
require "./project_native_instance_array_source"

module AdamasV2
  # The narrow source form that initializes a strong reference to the receiver.
  class ProjectNativeInstanceInitializerSource
    # Crystal can infer a later field as nilable after self has been used.
    # Only a single final assignment follows the implicit parameter writes.
    def self.self_write(origin : ProjectSourceOrigin, body : SyntaxNode) : Tuple(SyntaxNode, SyntaxNode)?
      return nil unless body.kind.method_body? && body.children.size == 1
      statement = origin.tree.resolve(body.children.first)
      return nil unless statement.kind.assign? && statement.children.size == 2
      target = origin.tree.resolve(statement.children.first)
      value = origin.tree.resolve(statement.children.last)
      name = target.name
      return nil unless target.kind.instance_variable? && target.children.empty? &&
                        name && name.starts_with?('@') && name.size > 1 &&
                        value.kind.var? && value.name == "self" && value.children.empty?
      {statement, target}
    end
  end

  enum ProjectNativeInstanceTypeKind
    NoValue
    Int32
    Bool
    Reference
    Int32Array
  end

  # A nominal type key is semantic within one authenticated source snapshot.
  # Source unit is deliberately absent: source refs below retain contribution
  # provenance while reopened declarations refer to one canonical nominal slot.
  class ProjectNativeInstanceTypeKey
    @issuer : ProjectNativeInstanceInventoryIssuer
    @qualified_path : Array(String)

    private def initialize(
      @issuer : ProjectNativeInstanceInventoryIssuer,
      path : Array(String),
      @kind : NominalKind,
    )
      raise ArgumentError.new("instance type path cannot be empty") if path.empty?
      @qualified_path = path.map { |part| String.new(part.to_slice) }
    end

    getter kind : NominalKind

    def qualified_path : Array(String)
      @qualified_path.map(&.dup)
    end

    def qualified_name : String
      @qualified_path.join("::")
    end

    def same_type?(other : ProjectNativeInstanceTypeKey) : Bool
      other.class == ProjectNativeInstanceTypeKey &&
        @issuer.same?(other.@issuer) &&
        @kind == other.@kind &&
        @qualified_path == other.@qualified_path
    end

    def ==(other : ProjectNativeInstanceTypeKey) : Bool
      same_type?(other)
    end

    def hash(hasher)
      @issuer.object_id.hash(hasher)
      @kind.hash(hasher)
      @qualified_path.hash(hasher)
    end

    protected def self.issue(
      issuer : ProjectNativeInstanceInventoryIssuer,
      path : Array(String),
      kind : NominalKind,
    ) : ProjectNativeInstanceTypeKey
      new(issuer, path, kind)
    end
  end

  # Issuer identity can only be minted by the exact inventory build path.
  class ProjectNativeInstanceInventoryIssuer
    private def initialize
    end

    protected def self.issue : ProjectNativeInstanceInventoryIssuer
      new
    end
  end

  class ProjectNativeInstanceValueType
    getter kind : ProjectNativeInstanceTypeKind
    getter nominal_key : ProjectNativeInstanceTypeKey?
    # The element count of an inline array, and zero for every other type.
    getter array_length : Int32

    private def initialize(@kind : ProjectNativeInstanceTypeKind, @nominal_key : ProjectNativeInstanceTypeKey? = nil, @array_length : Int32 = 0)
      raise ArgumentError.new("reference value type requires a nominal owner") if @kind.reference? && !@nominal_key
      raise ArgumentError.new("only reference types may carry a nominal owner") if !@kind.reference? && @nominal_key
      unless @kind.int32_array? ? 1 <= @array_length <= ProjectNativeInstanceArraySource::MAX_LENGTH : @array_length == 0
        raise ArgumentError.new("only an inline array carries an element count")
      end
    end

    def self.no_value : ProjectNativeInstanceValueType
      new(ProjectNativeInstanceTypeKind::NoValue)
    end

    def self.int32 : ProjectNativeInstanceValueType
      new(ProjectNativeInstanceTypeKind::Int32)
    end

    def self.bool : ProjectNativeInstanceValueType
      new(ProjectNativeInstanceTypeKind::Bool)
    end

    def self.reference(key : ProjectNativeInstanceTypeKey) : ProjectNativeInstanceValueType
      new(ProjectNativeInstanceTypeKind::Reference, key)
    end

    # Only a field may have this type. No parameter, result, or local does.
    def self.int32_array(length : Int32) : ProjectNativeInstanceValueType
      new(ProjectNativeInstanceTypeKind::Int32Array, nil, length)
    end

    def scalar? : Bool
      @kind.int32? || @kind.bool?
    end

    def same_type?(other : ProjectNativeInstanceValueType) : Bool
      return false unless other.class == ProjectNativeInstanceValueType && @kind == other.@kind &&
                          @array_length == other.@array_length
      if key = @nominal_key
        other.@nominal_key.try { |candidate| key.same_type?(candidate) } == true
      else
        other.@nominal_key.nil?
      end
    end
  end

  class ProjectNativeInstanceParameter
    getter syntax : ProjectHirNodeHandle
    getter value_type : ProjectNativeInstanceValueType
    getter instance_variable : Bool
    @name : String

    protected def initialize(
      @syntax : ProjectHirNodeHandle,
      name : String,
      @value_type : ProjectNativeInstanceValueType,
      @instance_variable : Bool,
    )
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end

    protected def self.issue(
      syntax : ProjectHirNodeHandle,
      name : String,
      value_type : ProjectNativeInstanceValueType,
      instance_variable : Bool,
    ) : ProjectNativeInstanceParameter
      new(syntax, name, value_type, instance_variable)
    end
  end

  class ProjectNativeInstanceField
    getter owner : ProjectNativeInstanceTypeKey
    getter declaration : ProjectHirNodeHandle
    getter index : Int32
    getter value_type : ProjectNativeInstanceValueType
    @name : String

    protected def initialize(
      @owner : ProjectNativeInstanceTypeKey,
      name : String,
      @declaration : ProjectHirNodeHandle,
      @index : Int32,
      @value_type : ProjectNativeInstanceValueType,
    )
      @name = String.new(name.to_slice)
    end

    def name : String
      String.new(@name.to_slice)
    end

    protected def self.issue(
      owner : ProjectNativeInstanceTypeKey,
      name : String,
      declaration : ProjectHirNodeHandle,
      index : Int32,
      value_type : ProjectNativeInstanceValueType,
    ) : ProjectNativeInstanceField
      new(owner, name, declaration, index, value_type)
    end
  end

  class ProjectNativeInstanceMethod
    getter owner : ProjectNativeInstanceTypeKey
    getter declaration : ProjectHirNodeHandle
    getter signature : ProjectHirNodeHandle
    getter body : ProjectHirNodeHandle
    getter result_type : ProjectNativeInstanceValueType
    getter no_alloc_span : SourceSpan?
    @name : String
    @parameters : Array(ProjectNativeInstanceParameter)

    protected def initialize(
      @owner : ProjectNativeInstanceTypeKey,
      name : String,
      @declaration : ProjectHirNodeHandle,
      @signature : ProjectHirNodeHandle,
      @body : ProjectHirNodeHandle,
      parameters : Array(ProjectNativeInstanceParameter),
      @result_type : ProjectNativeInstanceValueType,
      @no_alloc_span : SourceSpan?,
    )
      @name = String.new(name.to_slice)
      @parameters = parameters.dup
    end

    def name : String
      String.new(@name.to_slice)
    end

    def parameters : Array(ProjectNativeInstanceParameter)
      @parameters.dup
    end

    def no_alloc? : Bool
      !@no_alloc_span.nil?
    end

    # The first physical argument is always the exact receiver type. Explicit
    # source parameters follow in source order.
    def physical_parameter_types : Array(ProjectNativeInstanceValueType)
      [ProjectNativeInstanceValueType.reference(@owner)] + @parameters.map(&.value_type)
    end

    # A factory returns a new object of its owner's class. It takes references
    # and Int32 values in any order.
    def allocated_reference_signature? : Bool
      return false unless @result_type.nominal_key.try(&.same_type?(@owner))
      return false if @parameters.empty? || @parameters.any?(&.instance_variable)
      @parameters.all? { |p| p.value_type.kind.reference? || p.value_type.kind.int32? }
    end

    protected def self.issue(
      owner : ProjectNativeInstanceTypeKey,
      name : String,
      declaration : ProjectHirNodeHandle,
      signature : ProjectHirNodeHandle,
      body : ProjectHirNodeHandle,
      parameters : Array(ProjectNativeInstanceParameter),
      result_type : ProjectNativeInstanceValueType,
      no_alloc_span : SourceSpan?,
    ) : ProjectNativeInstanceMethod
      new(owner, name, declaration, signature, body, parameters, result_type, no_alloc_span)
    end
  end

  class ProjectNativeInstanceClass
    getter type_key : ProjectNativeInstanceTypeKey
    getter declaration : ProjectHirNodeHandle
    @fields : Array(ProjectNativeInstanceField)
    @methods : Array(ProjectNativeInstanceMethod)

    protected def initialize(
      @type_key : ProjectNativeInstanceTypeKey,
      @declaration : ProjectHirNodeHandle,
      fields : Array(ProjectNativeInstanceField),
      methods : Array(ProjectNativeInstanceMethod),
    )
      @fields = fields.dup
      @methods = methods.dup
    end

    def fields : Array(ProjectNativeInstanceField)
      @fields.dup
    end

    def methods : Array(ProjectNativeInstanceMethod)
      @methods.dup
    end

    def field(name : String) : ProjectNativeInstanceField?
      @fields.find(&.name.==(name))
    end

    def method(name : String, arity : Int32) : ProjectNativeInstanceMethod?
      @methods.find { |candidate| candidate.name == name && candidate.parameters.size == arity }
    end

    protected def self.issue(
      type_key : ProjectNativeInstanceTypeKey,
      declaration : ProjectHirNodeHandle,
      fields : Array(ProjectNativeInstanceField),
      methods : Array(ProjectNativeInstanceMethod),
    ) : ProjectNativeInstanceClass
      new(type_key, declaration, fields, methods)
    end
  end

  abstract class ProjectNativeInstanceInventoryBuildResult
  end

  class ProjectNativeInstanceInventoryBuilt < ProjectNativeInstanceInventoryBuildResult
    getter inventory : ProjectNativeInstanceInventory

    def initialize(@inventory : ProjectNativeInstanceInventory)
    end
  end

  class ProjectNativeInstanceInventoryRejected < ProjectNativeInstanceInventoryBuildResult
    getter code : String
    getter message : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, @message : String, @source : ProjectHirNodeHandle? = nil)
    end
  end

  private class ProjectNativeInstanceInventoryRefusal < Exception
    getter code : String
    getter source : ProjectHirNodeHandle?

    def initialize(@code : String, message : String, @source : ProjectHirNodeHandle? = nil)
      super(message)
    end
  end

  class ProjectNativeInstanceInventory
    getter bridge : ProjectHirNativeSourceBridge
    @issuer : ProjectNativeInstanceInventoryIssuer
    @classes : Array(ProjectNativeInstanceClass)

    private def initialize(
      @bridge : ProjectHirNativeSourceBridge,
      @issuer : ProjectNativeInstanceInventoryIssuer,
      classes : Array(ProjectNativeInstanceClass),
    )
      @classes = classes.dup
      validate_publication!
    end

    protected def self.issue(
      bridge : ProjectHirNativeSourceBridge,
      issuer : ProjectNativeInstanceInventoryIssuer,
      classes : Array(ProjectNativeInstanceClass),
    ) : ProjectNativeInstanceInventory
      new(bridge, issuer, classes)
    end

    def classes : Array(ProjectNativeInstanceClass)
      @classes.dup
    end

    def no_alloc_methods : Array(ProjectNativeInstanceMethod)
      @classes.flat_map(&.methods).select(&.no_alloc?)
    end

    def class_for_path(path : Array(String), kind : NominalKind = NominalKind::Class) : ProjectNativeInstanceClass?
      @classes.find do |candidate|
        key = candidate.type_key
        key.kind == kind && key.qualified_path == path
      end
    end

    def resolve_field(owner : ProjectNativeInstanceTypeKey, name : String) : ProjectNativeInstanceField?
      authenticate_type!(owner)
      class_for_path(owner.qualified_path, owner.kind).try(&.field(name))
    end

    def resolve_method(
      owner : ProjectNativeInstanceTypeKey,
      name : String,
      arity : Int32,
    ) : ProjectNativeInstanceMethod?
      raise ArgumentError.new("method arity must be nonnegative") if arity < 0
      authenticate_type!(owner)
      class_for_path(owner.qualified_path, owner.kind).try(&.method(name, arity))
    end

    def authenticate_type!(key : ProjectNativeInstanceTypeKey) : Nil
      raise ArgumentError.new("instance type key belongs to another inventory") unless key.class == ProjectNativeInstanceTypeKey &&
                                                                                       @classes.any? { |candidate| candidate.type_key.same_type?(key) }
    end

    def self.build(
      origins : ProjectSourceOrigins,
      budget : ProjectNominalIndexBudget,
    ) : ProjectNativeInstanceInventoryBuildResult
      unless origins.class == ProjectSourceOrigins
        return ProjectNativeInstanceInventoryRejected.new("InvalidSourceSeal", "instance inventory requires an exact ProjectSourceOrigins seal")
      end

      bridge_result = ProjectHirNativeSourceBridge.capture(origins, budget)
      return ProjectNativeInstanceInventoryRejected.new(
        "SourceBridgeRejected",
        bridge_result.message,
      ) if bridge_result.is_a?(ProjectHirRejected)
      bridge = bridge_result.as(ProjectHirNativeSourceBridge)
      if marker = no_raise_marker(bridge)
        return ProjectNativeInstanceInventoryRejected.new("NoRaiseUnproven", "no raise requires a closed stack program", marker)
      end
      issuer = ProjectNativeInstanceInventoryIssuer.issue
      builder = ProjectNativeInstanceInventoryBuilder.new(bridge, issuer, budget)
      ProjectNativeInstanceInventoryBuilt.new(builder.build)
    rescue ex : ProjectNativeInstanceInventoryRefusal
      ProjectNativeInstanceInventoryRejected.new(ex.code, ex.message.not_nil!, ex.source)
    rescue ex : ArgumentError | IndexError | OverflowError
      ProjectNativeInstanceInventoryRejected.new("InvalidInstanceSource", "instance inventory failed source validation")
    end

    # The instance runtime has no unwind summaries. This also covers
    # promised free functions outside the instance method inventory.
    def self.no_raise_marker(bridge : ProjectHirNativeSourceBridge)
      bridge.source_origins.origins.each do |origin|
        next unless origin.tree.language_profile.experimental_adamas?
        if marker = origin.tree.nodes.find(&.kind.no_raise_restriction?)
          return bridge.hir_snapshot.handle(origin.unit_key, origin.tree, marker.ref)
        end
      end
      nil
    end

    private def validate_publication! : Nil
      raise ArgumentError.new("instance inventory requires a successful HIR bridge") unless @bridge.class == ProjectHirNativeSourceBridge
      raise ArgumentError.new("instance inventory issuer is invalid") unless @issuer.class == ProjectNativeInstanceInventoryIssuer
      if ProjectNativeInstanceInventory.no_raise_marker(@bridge)
        raise ArgumentError.new("instance inventory cannot prove no raise")
      end
      seen = Set(Tuple(Array(String), NominalKind)).new
      @classes.each do |klass|
        key = klass.type_key
        raise ArgumentError.new("instance class type belongs to another inventory") unless key.@issuer.same?(@issuer)
        identity = {key.qualified_path, key.kind}
        raise ArgumentError.new("instance inventory has a duplicate canonical class") if seen.includes?(identity)
        seen << identity
        field_names = Set(String).new
        reference_fields = Set(ProjectNativeInstanceTypeKey).new
        klass.fields.each_with_index do |field, index|
          raise ArgumentError.new("instance field owner differs from containing class") unless field.owner.same_type?(key)
          raise ArgumentError.new("instance field order is not contiguous") unless field.index == index
          raise ArgumentError.new("instance field name is duplicated") unless field_names.add?(field.name)
          raise ArgumentError.new("instance field requires a value type") if field.value_type.kind.no_value?
          if target = field.value_type.nominal_key
            authenticate_type!(target)
            reference_fields << target
          end
        end
        method_resolution_keys = Set(Tuple(String, Int32)).new
        klass.methods.each do |method|
          raise ArgumentError.new("instance method owner differs from containing class") unless method.owner.same_type?(key)
          signature = @bridge.hir_snapshot.resolve(method.signature)
          origin = @bridge.source_origins.origin_for(method.signature.source_ref.unit_key) ||
                   raise ArgumentError.new("instance method signature is outside the source closure")
          marker = signature.children.last?.try do |ref|
            node = origin.tree.resolve(ref)
            node if node.kind.no_alloc_restriction?
          end
          unless signature.kind.method_signature? && method.no_alloc? == !marker.nil?
            raise ArgumentError.new("instance no alloc obligation differs from the source signature")
          end
          if span = method.no_alloc_span
            span.validate_for!(origin.revision)
            unless marker && span.same?(marker.span)
              raise ArgumentError.new("instance no alloc span differs from the source signature")
            end
          end
          parameters = method.parameters
          resolution_key = {method.name, parameters.size}
          raise ArgumentError.new("instance method resolution key is duplicated") unless method_resolution_keys.add?(resolution_key)
          physical = method.physical_parameter_types
          raise ArgumentError.new("instance method receiver must be physical parameter zero") unless physical.first?.try { |type| type.kind.reference? && type.nominal_key.try(&.same_type?(key)) } == true
          raise ArgumentError.new("instance method physical ABI lost explicit parameters") unless physical.size == parameters.size + 1
          factory = method.allocated_reference_signature?
          parameters.each do |parameter|
            target = parameter.value_type.nominal_key || next
            authenticate_type!(target)
            if method.name == "initialize"
              field = klass.field(parameter.name)
              unless parameter.instance_variable && field && field.value_type.same_type?(parameter.value_type)
                raise ArgumentError.new("reference initializer parameter must bind its exact instance field")
              end
            elsif !target.same_type?(key) || (factory && parameters.size > 1)
              matches_field = factory && reference_fields.includes?(target)
              unless matches_field || method.result_type.kind.int32?
                raise ArgumentError.new("a reference parameter of a method that returns a reference must match its owner or a factory field")
              end
            end
          end
          if target = method.result_type.nominal_key
            authenticate_type!(target)
            unless method.name != "initialize" &&
                   (target.same_type?(key) || reference_fields.includes?(target))
              raise ArgumentError.new("reference result must name its owner or a declared reference field type")
            end
          end
        end
      end
    end
  end

  private class ProjectNativeInstanceInventoryBuilder
    @class_keys = {} of Array(String) => ProjectNativeInstanceTypeKey
    @array_type_names = Set(ProjectNominalNodeRef).new

    def initialize(
      @bridge : ProjectHirNativeSourceBridge,
      @issuer : ProjectNativeInstanceInventoryIssuer,
      @budget : ProjectNominalIndexBudget,
    )
    end

    def build : ProjectNativeInstanceInventory
      sources = @bridge.hir_snapshot
      nominal = sources.nominal_index
      validate_builtin_reopening!(sources, nominal)
      class_events = nominal.source_declaration_events.select(&.syntax_kind.class_def?)
      validate_class_event_coverage!(class_events)
      class_slots = class_events.compact_map do |event|
        slot = nominal.slot_for_declaration(event.source_ref) ||
               raise refusal("MissingCanonicalClassSlot", "class declaration has no canonical nominal slot", sources.handle(event.source_ref))
        next unless slot.kind.class?
        validate_class_slot!(slot, event)
        path = qualified_path(slot)
        key = ProjectNativeInstanceTypeKey.issue(@issuer, path, slot.kind)
        @class_keys[path] = key
        {key, slot, event}
      end
      classes = class_slots.map { |key, slot, event| build_class(key, slot, event) }
      validate_array_type_names!
      ProjectNativeInstanceInventory.issue(@bridge, @issuer, classes)
    end

    # Merging source members into a pinned prelude type needs the whole
    # prelude definition. Without it, native output can accept a program that
    # Crystal rejects. Names under a prelude root are refused with it.
    private def validate_builtin_reopening!(
      sources : ProjectHirSourceSnapshot,
      nominal : ProjectNominalIndexSnapshot,
    ) : Nil
      builtin_roots = OwnerContextProfile.root_registrations.map(&.name).to_set
      nominal.source_declaration_events.each do |event|
        slot = nominal.slot_for_declaration(event.source_ref) || next
        root = qualified_path(slot).first? || next
        next unless builtin_roots.includes?(root)
        raise refusal(
          "BuiltinTypeReopeningUnsupported",
          "source contributions to the prelude name #{root} require its pinned definition before native selection",
          sources.handle(event.source_ref),
        )
      end
    end

    # Other declaration categories may remain partial while the native
    # instance slice is still complete for classes. Prove that every class
    # node in every sealed source unit has exactly one declaration event;
    # unknown non-class syntax is handled by the narrower ancestry/member and
    # expression consumers that actually depend on it.
    private def validate_class_event_coverage!(events : Array(ProjectNominalSourceDeclarationEvent)) : Nil
      expected = Set(ProjectNominalNodeRef).new
      @bridge.source_origins.origins.each do |origin|
        origin.tree.nodes.each do |node|
          next unless node.kind.class_def?
          expected << ProjectNominalNodeRef.new(origin.unit_key, origin.revision, origin.tree.arena_id, node.ref)
        end
      end
      actual = events.map(&.source_ref).to_set
      unless actual.size == events.size && actual == expected
        raise refusal("IncompleteClassDeclarationCoverage", "source class nodes and sealed class declaration events differ")
      end
    end

    # An array field names its type by a relative path. A source declaration
    # of that name in any scope could own it, so the sealed closure may
    # contain the name only inside the admitted array fields.
    private def validate_array_type_names! : Nil
      return if @array_type_names.empty?
      @bridge.source_origins.origins.each do |origin|
        origin.tree.nodes.each do |node|
          next unless node.name == ProjectNativeInstanceArraySource::TYPE_NAME
          handle = @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, node.ref)
          next if @array_type_names.includes?(handle.source_ref)
          raise refusal("ArrayTypeNameUnproved", "a program with array fields may name StaticArray only in them", handle)
        end
      end
    end

    private def build_class(
      key : ProjectNativeInstanceTypeKey,
      slot : ProjectNominalSlotView,
      event : ProjectNominalSourceDeclarationEvent,
    ) : ProjectNativeInstanceClass
      contributions = slot.contributions
      unless contributions.size == 1 && contributions.first.declaration_ref == event.source_ref
        raise refusal(
          "ClassReopeningUnsupported",
          "same-path class contributions require a semantic merge before instance selection",
          @bridge.hir_snapshot.handle(event.source_ref),
        )
      end

      origin = @bridge.source_origins.origin_for(event.source_ref.unit_key) ||
               raise refusal("ClassContributionOutsideClosure", "class contribution is outside the sealed source closure")
      declaration = @bridge.hir_snapshot.resolve(@bridge.hir_snapshot.handle(event.source_ref))
      unless declaration.kind.class_def? && !declaration.is_struct && !declaration.is_abstract &&
             declaration.children.size == 2
        raise refusal("UnsupportedClassHeader", "instance classes require a concrete simple class header", @bridge.hir_snapshot.handle(event.source_ref))
      end
      path_ref = event.name_path_ref || raise refusal("MissingClassPath", "class has no exact declaration path")
      unless contributions.first.name_path_ref == path_ref
        raise refusal("ClassPathContributionMismatch", "class path differs from its registered contribution")
      end
      validate_simple_path!(origin.tree, path_ref.node_ref, slot.name)
      body = origin.tree.resolve(declaration.children.last)
      unless body.kind.nominal_body? && body.ref != declaration.children.first
        raise refusal("UnsupportedClassBody", "class body is not an exact NominalBody", @bridge.hir_snapshot.handle(event.source_ref))
      end

      method_resolution_keys = Set(Tuple(String, Int32)).new
      prepared_methods = [] of Tuple(SyntaxNode, SyntaxNode, SyntaxNode, Array(ProjectNativeInstanceParameter), ProjectNativeInstanceValueType, SourceSpan?)
      body.children.each do |member_ref|
        member = origin.tree.resolve(member_ref)
        unless member.kind.method_def? && member.visibility.nil? && !member.is_abstract && member.name
          raise refusal("UnsupportedClassMember", "instance class admits only direct public concrete methods", @bridge.hir_snapshot.handle(event.source_ref))
        end
        if member.children.size == 3 && origin.tree.resolve(member.children.first).kind.method_self_receiver?
          name = member.name.not_nil!
          code = name == "new" ? "ExplicitConstructorUnsupported" : "StaticClassMethodUnsupported"
          message = name == "new" ? "explicit self.new is selected and not yet implemented" : "class-level method is outside the instance profile"
          raise refusal(code, message, @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref))
        end
        unless member.children.size == 2
          raise refusal("UnsupportedInstanceMethodShape", "instance method must have exact signature and body children", @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref))
        end
        signature = origin.tree.resolve(member.children.first)
        method_body = origin.tree.resolve(member.children.last)
        unless signature.kind.method_signature? && method_body.kind.method_body?
          raise refusal("UnsupportedInstanceMethodShape", "instance method signature/body shape is unsupported", @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref))
        end
        method_handle = @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref)
        method_event = @bridge.hir_snapshot.nominal_index.source_declaration_events.find do |candidate|
          candidate.source_ref == method_handle.source_ref
        end || raise refusal("MissingMethodSourceFact", "instance method has no exact captured declaration event", method_handle)
        if method_event.callable_forall_list_ref
          raise refusal("GenericMethodUnsupported", "method-level forall signatures are outside the instance profile", method_handle)
        end
        parameters, result_type, no_alloc_span = parse_signature(origin, signature, member.name == "initialize" ? nil : key)
        resolution_key = {member.name.not_nil!, parameters.size}
        unless method_resolution_keys.add?(resolution_key)
          raise refusal(
            "DuplicateMethodResolutionKey",
            "same-owner methods with the same name and arity require source-order redefinition or overload dispatch",
            @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref),
          )
        end
        prepared_methods << {member, signature, method_body, parameters, result_type, no_alloc_span}
      end

      initializer_declarations = prepared_methods.select { |entry| entry[0].name == "initialize" }
      raise refusal("MissingInitializer", "first instance profile requires an explicit initialize method", @bridge.hir_snapshot.handle(event.source_ref)) if initializer_declarations.empty?
      if initializer_declarations.size != 1
        raise refusal(
          "MultipleInitializersUnsupported",
          "multiple initialize arities require Crystal constructor dispatch and field-initialization analysis",
          @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, initializer_declarations[1][0].ref),
        )
      end

      fields = [] of ProjectNativeInstanceField
      methods = [] of ProjectNativeInstanceMethod
      prepared_methods.each do |entry|
        member, signature, method_body, parameters, result_type, no_alloc_span = entry
        parameters.each do |parameter|
          next unless parameter.instance_variable
          unless member.name == "initialize"
            raise refusal("IvarParameterOutsideInitializer", "ivar parameters are admitted only on initialize", parameter.syntax)
          end
          name = parameter.name
          if fields.any? { |field| field.name == name }
            raise refusal("DuplicateInstanceField", "initializer declares the same instance field twice", parameter.syntax)
          end
          fields << ProjectNativeInstanceField.issue(key, name, parameter.syntax, fields.size, parameter.value_type)
        end
        if member.name == "initialize" && (write = ProjectNativeInstanceInitializerSource.self_write(origin, method_body))
          target = write.last
          name = target.name.not_nil![1..]
          field_declaration = @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, target.ref)
          if fields.any? { |field| field.name == name }
            raise refusal("DuplicateInstanceField", "initializer writes the same instance field twice", field_declaration)
          end
          fields << ProjectNativeInstanceField.issue(key, name, field_declaration, fields.size, ProjectNativeInstanceValueType.reference(key))
        end
        if member.name == "initialize" && (arrays = ProjectNativeInstanceArraySource.writes(origin, method_body))
          arrays.each do |array|
            field_declaration = @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, array.target.ref)
            if fields.any? { |field| field.name == array.field_name }
              raise refusal("DuplicateInstanceField", "initializer writes the same instance field twice", field_declaration)
            end
            fields << ProjectNativeInstanceField.issue(key, array.field_name, field_declaration, fields.size,
              ProjectNativeInstanceValueType.int32_array(array.length))
            @array_type_names << @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, array.type_name.ref).source_ref
          end
        end
        methods << ProjectNativeInstanceMethod.issue(
          key,
          member.name.not_nil!,
          @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, member.ref),
          @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, signature.ref),
          @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, method_body.ref),
          parameters,
          result_type,
          no_alloc_span,
        )
      end
      ProjectNativeInstanceClass.issue(
        key,
        @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, declaration.ref),
        fields,
        methods,
      )
    end

    private def parse_signature(
      origin : ProjectSourceOrigin,
      signature : SyntaxNode,
      reference_owner : ProjectNativeInstanceTypeKey?,
    ) : Tuple(Array(ProjectNativeInstanceParameter), ProjectNativeInstanceValueType, SourceSpan?)
      children = signature.children
      no_alloc_span : SourceSpan? = nil
      if last = children.last?
        marker = origin.tree.resolve(last)
        if marker.kind.no_alloc_restriction?
          unless reference_owner && marker.children.empty? && children.size >= 2
            raise refusal("UnsupportedNoAllocRestriction", "no alloc requires a concrete non-initializer instance signature",
              @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, marker.ref))
          end
          marker.span.validate_for!(origin.revision)
          result = origin.tree.resolve(children[-2])
          layout = SyntaxSourceLayout.new(origin.revision, language_profile: origin.tree.language_profile)
          unless origin.tree.language_profile.experimental_adamas? && result.kind.common_type_root? &&
                 layout.skip_horizontal_only(result.span.end_byte, marker.span.start_byte) == marker.span.start_byte &&
                 AdamasFailureSyntax.no_alloc_follows?(layout, origin.revision, result.span.end_byte)
            raise refusal("UnsupportedNoAllocRestriction", "no alloc must be the source-owned final signature clause",
              @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, marker.ref))
          end
          no_alloc_span = marker.span
          children.pop
        end
      end
      parameters = [] of ProjectNativeInstanceParameter
      result_ref = nil.as(NodeRef?)
      saw_result = false
      parameter_names = Set(String).new
      children.each do |child_ref|
        node = origin.tree.resolve(child_ref)
        if node.kind.method_parameter? || node.kind.instance_variable_parameter?
          raise refusal("ParameterOrderUnsupported", "method result annotation must follow all parameters") if saw_result
          unless node.name && node.children.size == 1 && node.external_parameter_name.nil?
            raise refusal("UnsupportedParameterShape", "instance parameters require one exact type and no default/label", @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, node.ref))
          end
          name = node.name.not_nil!
          raise refusal("DuplicateParameter", "instance parameter name is duplicated", @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, node.ref)) unless parameter_names.add?(name)
          value_type = parse_method_type(origin, node.children.first, reference_owner,
            allow_class_reference: (reference_owner.nil? && node.kind.instance_variable_parameter?) ||
                                   (!reference_owner.nil? && node.kind.method_parameter?))
          parameters << ProjectNativeInstanceParameter.issue(
            @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, node.ref),
            name,
            value_type,
            node.kind.instance_variable_parameter?,
          )
        elsif node.kind.method_block_parameter? || node.kind.method_keyword_separator?
          raise refusal("UnsupportedParameterShape", "instance methods do not admit block parameters or keyword-only parameters", @bridge.hir_snapshot.handle(origin.unit_key, origin.tree, node.ref))
        else
          raise refusal("DuplicateMethodResult", "method signature has more than one result annotation") if result_ref
          saw_result = true
          result_ref = child_ref
        end
      end

      if reference_owner.nil? && result_ref.nil?
        return {parameters, ProjectNativeInstanceValueType.no_value, no_alloc_span}
      end
      result_ref || raise refusal("MissingMethodResult", "non-initializer instance methods require a result annotation")
      {parameters, parse_method_type(origin, result_ref.not_nil!, reference_owner, allow_class_reference: !reference_owner.nil?), no_alloc_span}
    end

    private def parse_method_type(
      origin : ProjectSourceOrigin,
      ref : NodeRef,
      reference_owner : ProjectNativeInstanceTypeKey?,
      allow_class_reference : Bool,
    ) : ProjectNativeInstanceValueType
      tree = origin.tree
      node = tree.resolve(ref)
      if node.kind.path? && node.path_is_absolute
        path = node.children.map do |segment_ref|
          segment = tree.resolve(segment_ref)
          segment.name if segment.kind.path_segment?
        end
        return ProjectNativeInstanceValueType.int32 if path == ["Int32"]
        return ProjectNativeInstanceValueType.bool if path == ["Bool"]
        if reference_owner && path == reference_owner.qualified_path
          return ProjectNativeInstanceValueType.reference(reference_owner)
        end
        if allow_class_reference && path.none?(&.nil?)
          if target = @class_keys[path.compact]?
            return ProjectNativeInstanceValueType.reference(target)
          end
        end
      end

      types = if allow_class_reference
                "::Int32, ::Bool, or an inventoried class"
              elsif reference_owner
                "::Int32, ::Bool, or ::#{reference_owner.qualified_name}"
              else
                "::Int32 or ::Bool"
              end
      raise refusal("UnsupportedInstanceType", "instance annotations must use exact absolute #{types} syntax", @bridge.hir_snapshot.handle(origin.unit_key, tree, ref))
    end

    private def validate_class_slot!(
      slot : ProjectNominalSlotView,
      event : ProjectNominalSourceDeclarationEvent,
    ) : Nil
      raise refusal("UnsupportedClassKind", "only concrete nongeneric classes are admitted") unless slot.kind.class? && !slot.is_abstract && slot.generic_header.nil? &&
                                                                                                    event.declaration_kind.class? && event.visibility.public? &&
                                                                                                    event.generic_parameter_list_ref.nil?
      validate_ancestry!(slot)
    end

    private def validate_ancestry!(slot : ProjectNominalSlotView) : Nil
      nominal = @bridge.hir_snapshot.nominal_index
      current = nominal.parent_slot(slot) ||
                raise refusal("BrokenNominalAncestry", "class has no canonical parent namespace")
      until current.kind.root?
        raise refusal("UnsupportedClassAncestry", "class ancestry may contain only ordinary nongeneric modules") unless current.kind.module? && current.generic_header.nil?
        parent = nominal.parent_slot(current) ||
                 raise refusal("BrokenNominalAncestry", "module has no canonical parent namespace")
        current.contributions.each do |contribution|
          event = nominal.source_declaration_events.find { |candidate| candidate.source_ref == contribution.declaration_ref } ||
                  raise refusal("MissingModuleContribution", "module contribution has no exact source declaration")
          unless event.syntax_kind.module_def? && event.declaration_kind.module? &&
                 event.visibility.public? && event.generic_parameter_list_ref.nil? &&
                 event.lexical_owner_namespace_ref.id == parent.id &&
                 event.name_path_ref == contribution.name_path_ref
            raise refusal("UnsupportedModuleContribution", "module ancestry contribution is not public/simple/owned by its canonical parent")
          end
          origin = @bridge.source_origins.origin_for(contribution.declaration_ref.unit_key) ||
                   raise refusal("ModuleContributionOutsideClosure", "module contribution is outside the source seal")
          validate_simple_path!(origin.tree, contribution.name_path_ref.node_ref, current.name)
          declaration = origin.tree.resolve(contribution.declaration_ref.node_ref)
          unless declaration.kind.module_def? && declaration.children.size == 2 &&
                 origin.tree.resolve(declaration.children.last).kind.nominal_body?
            raise refusal("UnsupportedModuleShape", "module ancestry declaration must have a simple module body")
          end
        end
        current = parent
      end
    end

    private def qualified_path(slot : ProjectNominalSlotView) : Array(String)
      nominal = @bridge.hir_snapshot.nominal_index
      names = [slot.name]
      current = nominal.parent_slot(slot) ||
                raise refusal("BrokenNominalAncestry", "class has no canonical parent")
      until current.kind.root?
        names << current.name
        current = nominal.parent_slot(current) ||
                  raise refusal("BrokenNominalAncestry", "nominal path has a broken parent chain")
      end
      names.reverse
    end

    private def validate_simple_path!(tree : SyntaxTree, path_ref : NodeRef, expected_name : String) : Nil
      path = tree.resolve(path_ref)
      unless path.kind.path? && !path.path_is_absolute && path.children.size == 1
        raise refusal("QualifiedDeclarationHeader", "type declarations require one simple relative path segment")
      end
      segment = tree.resolve(path.children.first)
      unless segment.kind.path_segment? && segment.name == expected_name
        raise refusal("DeclarationHeaderMismatch", "source header differs from canonical nominal slot")
      end
    end

    private def refusal(
      code : String,
      message : String,
      source : ProjectHirNodeHandle? = nil,
    ) : ProjectNativeInstanceInventoryRefusal
      ProjectNativeInstanceInventoryRefusal.new(code, message, source)
    end
  end
end
