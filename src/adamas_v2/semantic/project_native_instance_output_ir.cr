require "../native/project_native_core_bindings"

module AdamasV2
  # Authenticates the supported root-level free puts call form. The program IR
  # separately proves that argument_source has the type argument_kind.
  class ProjectNativeRootPutsCallSiteBinding
    getter inventory : ProjectNativeInstanceInventory
    getter definition : ProjectNativeCoreBinding
    getter source : ProjectHirNodeHandle
    getter argument_source : ProjectHirNodeHandle
    getter argument_kind : ProjectNativeInstanceTypeKind

    private def initialize(
      @inventory : ProjectNativeInstanceInventory,
      @definition : ProjectNativeCoreBinding,
      @source : ProjectHirNodeHandle,
      @argument_source : ProjectHirNodeHandle,
      @argument_kind : ProjectNativeInstanceTypeKind,
    )
      validate!
    end

    protected def self.issue(
      inventory : ProjectNativeInstanceInventory,
      definition : ProjectNativeCoreBinding,
      source : ProjectHirNodeHandle,
      argument_source : ProjectHirNodeHandle,
      argument_kind : ProjectNativeInstanceTypeKind,
    ) : ProjectNativeRootPutsCallSiteBinding
      new(inventory, definition, source, argument_source, argument_kind)
    end

    def effect : ProjectNativeCoreEffect
      ProjectNativeCoreEffect::WritesStdout
    end

    def selected_signature : String
      "pinned free ::puts(*objects) : ::Nil with one source-proven ::#{@argument_kind} argument"
    end

    def authorized_for?(
      inventory : ProjectNativeInstanceInventory,
      bindings : ProjectNativeCoreBindingSet,
      source : ProjectHirNodeHandle,
      argument_source : ProjectHirNodeHandle,
    ) : Bool
      return false unless @inventory.same?(inventory) &&
                          @source.source_ref == source.source_ref &&
                          @argument_source.source_ref == argument_source.source_ref
      selected = bindings.root_puts_definition_for(inventory)
      return false unless selected && selected.same?(@definition)
      validate!
      true
    rescue ex : ArgumentError | IndexError
      false
    end

    private def validate! : Nil
      raise ArgumentError.new("puts call binding requires an Int32 or Bool argument") unless @argument_kind.int32? || @argument_kind.bool?
      raise ArgumentError.new("puts call binding requires exact inventory and root-free definition") unless @inventory.class == ProjectNativeInstanceInventory &&
                                                                                                            @definition.operation.root_free_puts_definition? &&
                                                                                                            @definition.authorized_for?(@inventory, ProjectNativeCoreBindingOperation::RootFreePutsDefinition)
      root = @inventory.bridge.source_origins.root_origin
      raise ArgumentError.new("puts call and argument must be exact root-unit source handles") unless @source.source_ref.unit_key == root.unit_key &&
                                                                                                      @argument_source.source_ref.unit_key == root.unit_key
      call = @inventory.bridge.hir_snapshot.resolve(@source)
      @inventory.bridge.hir_snapshot.resolve(@argument_source)
      raise ArgumentError.new("puts call must be direct and unqualified with one positional argument") unless call.kind.call? && call.name == "puts" &&
                                                                                                              call.call_form.try(&.parenthesized_direct?) == true &&
                                                                                                              call.children.size == 1 &&
                                                                                                              !root.tree.resolve(call.children.first).kind.named_argument? &&
                                                                                                              !root.tree.resolve(call.children.first).kind.block_argument? &&
                                                                                                              call.children.first == @argument_source.source_ref.node_ref
      root_node = root.tree.resolve(root.tree.root)
      root_refs = root_node.kind.expressions? ? root_node.children : [root_node.ref]
      raise ArgumentError.new("puts call must be an exact root-level free-name expression") unless root_refs.includes?(@source.source_ref.node_ref)
      @inventory.bridge.to_hir(root.ref(root.tree.root))
    end
  end

  class ProjectNativeRootPutsCallSiteResolver
    def self.resolve(
      inventory : ProjectNativeInstanceInventory,
      bindings : ProjectNativeCoreBindingSet,
      source : ProjectHirNodeHandle,
      argument_source : ProjectHirNodeHandle,
      argument_kind : ProjectNativeInstanceTypeKind,
    ) : ProjectNativeRootPutsCallSiteBinding?
      return nil unless inventory.class == ProjectNativeInstanceInventory && bindings.class == ProjectNativeCoreBindingSet
      definition = bindings.root_puts_definition_for(inventory)
      return nil unless definition
      ProjectNativeRootPutsCallSiteBinding.issue(inventory, definition.not_nil!, source, argument_source, argument_kind)
    rescue ex : ArgumentError | IndexError | OverflowError
      nil
    end
  end
end
