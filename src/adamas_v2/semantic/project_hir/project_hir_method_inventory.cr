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
    @methods_by_signature : Hash(Tuple(ProjectHirNominalTypeKey, String, Int32), ProjectHirMethodRecord)

    private def initialize(
      @sources : ProjectHirSourceSnapshot,
      methods : Array(ProjectHirMethodRecord),
      methods_by_signature : Hash(Tuple(ProjectHirNominalTypeKey, String, Int32), ProjectHirMethodRecord),
    )
      @methods = methods.dup
      @methods_by_signature = methods_by_signature.dup
    end

    def methods : Array(ProjectHirMethodRecord)
      @methods.dup
    end

    def method_for(
      owner_type : ProjectHirNominalTypeKey,
      method_name : String,
      arity : Int32 = 0,
    ) : ProjectHirMethodRecord?
      @methods_by_signature[{owner_type, method_name, arity}]?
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
      methods_by_signature = {} of Tuple(ProjectHirNominalTypeKey, String, Int32) => ProjectHirMethodRecord
      resolver = new(captured, methods, methods_by_signature)
      root_key = parsed.sources.root

      stable_parse_keys(parsed).each do |unit_key|
        tree = captured.tree_for(unit_key)
        top_level_refs(tree).each do |top_ref|
          owner = tree.resolve(top_ref)
          # ProjectHirSourceSnapshot has already authenticated every require
          # marker and edge against this captured local closure.
          next if owner.kind.require?

          unless owner.kind.class_def?
            if unit_key == root_key && owner.kind.call?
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

          owner_type = resolver.resolve_root_class_path(unit_key, tree, owner.children.first)
          body = tree.resolve(owner.children.last)
          raise ArgumentError.new("root class has a non-nominal body") unless body.kind.nominal_body?
          members = body.children
          next if members.empty?
          members.each do |member_ref|
            definition = tree.resolve(member_ref)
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
            declared_result_type = resolver.resolve_root_class_path(unit_key, tree, result_ref)
            method_name = String.new(definition.name.not_nil!.to_slice)
            signature_key = {owner_type.key, method_name, 0}
            if methods_by_signature.has_key?(signature_key)
              raise ArgumentError.new("method inventory contains a duplicate direct signature")
            end

            record = ProjectHirMethodRecord.new(
              owner_type.key,
              method_name,
              captured.handle(unit_key, tree, definition.ref),
              captured.handle(unit_key, tree, signature.ref),
              captured.handle(unit_key, tree, method_body.ref),
              declared_result_type.key
            )
            methods << record
            methods_by_signature[signature_key] = record
          end
        end
      end

      new(captured, methods, methods_by_signature)
    rescue ex : ProjectHirNominalPathFailure
      ProjectHirRejected.new(ex.code, ex.message.not_nil!, ex.result)
    rescue ex : ArgumentError | IndexError
      ProjectHirRejected.new("UnsupportedCrossUnitHirShape", ex.message.not_nil!)
    end

    private def self.top_level_refs(tree : SyntaxTree) : Array(NodeRef)
      root = tree.resolve(tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [tree.root]
    end

    private def self.stable_parse_keys(parsed : ParsedSourceSnapshot) : Array(SourceUnitKey)
      parsed.parses.keys.sort_by { |key| {key.workspace_id, key.uri, key.resolution_root_id} }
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
