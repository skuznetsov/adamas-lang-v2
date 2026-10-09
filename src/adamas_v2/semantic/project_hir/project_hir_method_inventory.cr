# Compiler-internal project HIR declaration and direct-method inventory.
module AdamasV2
  class ProjectHirNominalTypeResolution
    getter key : ProjectHirNominalTypeKey
    getter slot : ProjectNominalSlotView
    getter declaration : ProjectHirNodeHandle

    def initialize(@key : ProjectHirNominalTypeKey, @slot : ProjectNominalSlotView, @declaration : ProjectHirNodeHandle)
    end
  end

  class ProjectHirMethodRecord
    getter owner_type : ProjectHirNominalTypeKey
    getter method_name : String
    getter declaration : ProjectHirNodeHandle
    getter signature : ProjectHirNodeHandle
    getter body : ProjectHirNodeHandle
    getter declared_result_type : ProjectHirNominalTypeKey

    def initialize(
      @owner_type : ProjectHirNominalTypeKey,
      method_name : String,
      @declaration : ProjectHirNodeHandle,
      @signature : ProjectHirNodeHandle,
      @body : ProjectHirNodeHandle,
      @declared_result_type : ProjectHirNominalTypeKey,
    )
      @method_name = String.new(method_name.to_slice)
    end
  end

  class ProjectHirMethodInventory
    getter sources : ProjectHirSourceSnapshot
    @methods : Array(ProjectHirMethodRecord)

    private def initialize(@sources : ProjectHirSourceSnapshot, methods : Array(ProjectHirMethodRecord))
      @methods = methods.dup
    end

    def methods : Array(ProjectHirMethodRecord)
      @methods.dup
    end

    def method_for(owner_type : ProjectHirNominalTypeKey, method_name : String) : ProjectHirMethodRecord?
      matches = @methods.select { |item| item.owner_type == owner_type && item.method_name == method_name }
      raise ArgumentError.new("captured method inventory contains duplicate direct candidates") if matches.size > 1
      matches.first?
    end

    def resolve_root_class_path(unit_key : SourceUnitKey, tree : SyntaxTree, path_ref : NodeRef) : ProjectHirNominalTypeResolution
      path = tree.resolve(path_ref)
      unless path.kind.path? && !path.path_is_absolute && path.children.size == 1
        raise ArgumentError.new("HIR slice supports one relative root nominal path")
      end
      segment = tree.resolve(path.children.first)
      unless segment.kind.path_segment? && segment.name
        raise ArgumentError.new("HIR path segment lacks exact source identity")
      end

      qualified_path = ProjectNominalNodeRef.new(unit_key, tree.revision, tree.arena_id, path_ref)
      query = sources.nominal_path(qualified_path)
      found = case query
              when ProjectHirNominalPathFound
                query.source_result
              when ProjectHirNominalPathUnknown, ProjectHirNominalPathAbsent, ProjectHirNominalPathInvalidReference
                raise ProjectHirNominalPathFailure.new(query)
              else
                raise ArgumentError.new("nominal query returned an unsupported result")
              end
      raise ArgumentError.new("nominal path result belongs to another index") unless found.snapshot_id.same?(sources.nominal_index.identity)

      slot = found.slot
      unless slot.kind.class? && !slot.is_abstract && slot.parent_slot_id == 0_i64 &&
             slot.generic_header.nil? && slot.name == segment.name
        raise ArgumentError.new("HIR type path is not a unique direct root class")
      end
      contributions = slot.contributions
      raise ArgumentError.new("HIR type path has reopening or partial-inventory contributions") unless contributions.size == 1

      contribution = contributions.first
      declaration_tree = sources.tree_for(contribution.declaration_ref.unit_key)
      declaration_handle = sources.handle(contribution.declaration_ref)
      declaration = sources.resolve(declaration_handle)
      unless declaration.kind.class_def? && declaration.children.size == 2 &&
             declaration.children.first == contribution.name_path_ref.node_ref
        raise ArgumentError.new("nominal contribution is not the exact captured class declaration")
      end
      declaration_path = declaration_tree.resolve(contribution.name_path_ref.node_ref)
      names = root_path_names(declaration_tree, declaration_path.ref)
      unless names == [slot.name] && contribution.name_path_ref.unit_key == contribution.declaration_ref.unit_key &&
             contribution.name_path_ref.source_revision.id == contribution.declaration_ref.source_revision.id &&
             contribution.name_path_ref.arena_id == contribution.declaration_ref.arena_id
        raise ArgumentError.new("nominal contribution path does not match its direct root declaration")
      end

      owned_slot = sources.nominal_index.slot_for_declaration(contribution.declaration_ref)
      unless owned_slot && owned_slot.not_nil!.id == slot.id
        raise ArgumentError.new("nominal slot does not own its exact declaration contribution")
      end
      key = ProjectHirNominalTypeKey.new(contribution.declaration_ref.unit_key, names, slot.kind)
      ProjectHirNominalTypeResolution.new(key, slot, declaration_handle)
    end

    def self.build(
      parsed : ParsedSourceSnapshot,
      budget : ProjectNominalIndexBudget,
    ) : ProjectHirMethodInventory | ProjectHirRejected
      sources = ProjectHirSourceSnapshot.capture(parsed, budget)
      return sources if sources.is_a?(ProjectHirRejected)
      captured = sources.as(ProjectHirSourceSnapshot)
      methods = [] of ProjectHirMethodRecord
      inventory = new(captured, methods)
      require_count = 0
      receiver_call_count = 0
      root_key = parsed.sources.root
      unless parsed.sources.units.size == 2 && parsed.sources.local_requires.size == 1
        raise ArgumentError.new("HIR S0 requires exactly a two-unit, one-require captured closure")
      end

      captured.parse_keys.each do |unit_key|
        tree = captured.tree_for(unit_key)
        top_level_refs(tree).each do |top_ref|
          owner = tree.resolve(top_ref)
          unless owner.kind.class_def?
            if unit_key == root_key && owner.kind.require?
              require_count += 1
              unless owner.value == "./lib" && owner.children.empty? && owner.name.nil?
                raise ArgumentError.new("HIR S0 requires one exact root require of ./lib")
              end
              next
            end
            if unit_key == root_key && owner.kind.call?
              receiver_call_count += 1
              unless owner.call_form.try(&.receiver_parenthesized?) == true && owner.children.size == 1 && owner.name
                raise ArgumentError.new("HIR S0 accepts only a direct zero-argument parenthesized receiver call")
              end
              next
            end
            raise ArgumentError.new("HIR S0 refuses unsupported top-level declarations or expressions")
          end
          unless owner.children.size == 2
            raise ArgumentError.new("HIR S0 refuses an incomplete root class declaration")
          end

          owner_type = inventory.resolve_root_class_path(unit_key, tree, owner.children.first)
          body = tree.resolve(owner.children.last)
          raise ArgumentError.new("root class has a non-nominal body") unless body.kind.nominal_body?
          members = body.children
          next if members.empty?
          raise ArgumentError.new("method inventory requires one direct method per populated root class") unless members.size == 1

          definition = tree.resolve(members.first)
          unless definition.kind.method_def? && definition.visibility.nil? && definition.children.size == 3
            raise ArgumentError.new("method inventory refuses wrapped, overloaded, or unsupported members")
          end
          receiver = tree.resolve(definition.children[0])
          signature = tree.resolve(definition.children[1])
          method_body = tree.resolve(definition.children[2])
          unless receiver.kind.method_self_receiver? && receiver.value == "self" &&
                 signature.kind.method_signature? && signature.children.size == 1 &&
                 method_body.kind.method_body? && definition.name
            raise ArgumentError.new("method inventory requires one direct zero-argument self method")
          end

          result_ref = signature.children.first
          declared_result_type = inventory.resolve_root_class_path(unit_key, tree, result_ref)
          methods << ProjectHirMethodRecord.new(
            owner_type.key,
            definition.name.not_nil!,
            captured.handle(unit_key, tree, definition.ref),
            captured.handle(unit_key, tree, signature.ref),
            captured.handle(unit_key, tree, method_body.ref),
            declared_result_type.key
          )
        end
      end

      unless require_count == 1 && receiver_call_count == 1
        raise ArgumentError.new("HIR S0 requires exactly one root require and one receiver call")
      end

      new(captured, methods)
    rescue ex : ProjectHirNominalPathFailure
      ProjectHirRejected.new(ex.code, ex.message.not_nil!, ex.result)
    rescue ex : ArgumentError | IndexError
      ProjectHirRejected.new("UnsupportedCrossUnitHirShape", ex.message.not_nil!)
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end

    private def root_path_names(tree : SyntaxTree, path_ref : NodeRef) : Array(String)
      path = tree.resolve(path_ref)
      raise ArgumentError.new("HIR requires a relative path") unless path.kind.path? && !path.path_is_absolute
      raise ArgumentError.new("HIR slice requires one root path segment") unless path.children.size == 1
      segment = tree.resolve(path.children.first)
      raise ArgumentError.new("HIR root segment is not an identifier") unless segment.kind.path_segment? && segment.name
      [segment.name.not_nil!]
    end
  end
end
