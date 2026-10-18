# Compiler-internal project HIR receiver-call binding; no lowering.
# The result key comes from the captured declaration annotation; this is not
# body typechecking, overload resolution, or a claim that the call is executable.
module AdamasV2
  class ProjectHirCallBinding
    getter call : ProjectHirNodeHandle
    getter owner_type : ProjectHirNominalTypeKey
    getter method_name : String
    getter declared_result_type : ProjectHirNominalTypeKey
    getter method : ProjectHirMethodRecord

    def initialize(
      @call : ProjectHirNodeHandle,
      @owner_type : ProjectHirNominalTypeKey,
      method_name : String,
      @declared_result_type : ProjectHirNominalTypeKey,
      @method : ProjectHirMethodRecord,
    )
      @method_name = String.new(method_name.to_slice)
    end
  end

  class ProjectHirCallBindingIndex
    getter inventory : ProjectHirMethodInventory
    @bindings : Array(ProjectHirCallBinding)

    private def initialize(@inventory : ProjectHirMethodInventory, bindings : Array(ProjectHirCallBinding))
      @bindings = bindings.dup
    end

    def bindings : Array(ProjectHirCallBinding)
      @bindings.dup
    end

    def resolve_node(handle : ProjectHirNodeHandle) : SyntaxNode
      inventory.sources.resolve(handle)
    end

    def self.build(
      parsed : ParsedSourceSnapshot,
      budget : ProjectNominalIndexBudget,
    ) : ProjectHirCallBindingIndex | ProjectHirRejected
      inventory_result = ProjectHirMethodInventory.build(parsed, budget)
      return inventory_result if inventory_result.is_a?(ProjectHirRejected)
      inventory = inventory_result.as(ProjectHirMethodInventory)
      bindings = [] of ProjectHirCallBinding
      root_key = parsed.sources.root
      tree = inventory.sources.tree_for(root_key)
      top_level_refs(tree).each do |ref|
        call = tree.resolve(ref)
        next unless call.kind.call? && call.call_form.try(&.receiver_parenthesized?) == true
        unless call.children.size == 1 && call.name
          raise ArgumentError.new("HIR receiver call must be direct and zero-argument")
        end

        receiver_ref = call.children.first
        receiver_type = inventory.resolve_root_class_path(root_key, tree, receiver_ref)
        method = inventory.method_for(receiver_type.key, call.name.not_nil!, 0)
        raise ArgumentError.new("explicit receiver has no unique captured direct method") unless method

        bindings << ProjectHirCallBinding.new(
          inventory.sources.handle(root_key, tree, call.ref),
          receiver_type.key,
          call.name.not_nil!,
          method.not_nil!.declared_result_type,
          method.not_nil!
        )
      end

      new(inventory, bindings)
    rescue ex : ProjectHirNominalPathFailure
      ProjectHirRejected.new(ex.code, ex.message.not_nil!, ex.result)
    rescue ex : ArgumentError | IndexError
      ProjectHirRejected.new("UnresolvedCrossUnitCall", ex.message.not_nil!)
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end
  end
end
