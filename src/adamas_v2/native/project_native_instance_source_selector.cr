require "set"
require "./scalar_program"
require "../semantic/project_native_instance_inventory"
require "./project_source_origin"

module AdamasV2
  abstract class ProjectNativeInstanceSourceSelection
  end

  class ProjectNativeInstanceSourceSelectionNotSelected < ProjectNativeInstanceSourceSelection
  end

  class ProjectNativeInstanceSourceSelectionSelected < ProjectNativeInstanceSourceSelection
    getter constructor_call : ProjectSourceRef

    @qualified_path : Array(String)

    private def initialize(@constructor_call : ProjectSourceRef, qualified_path : Array(String))
      @qualified_path = qualified_path.map { |part| String.new(part.to_slice) }
    end

    protected def self.issue(constructor_call : ProjectSourceRef, qualified_path : Array(String)) : ProjectNativeInstanceSourceSelectionSelected
      new(constructor_call, qualified_path)
    end

    def qualified_path : Array(String)
      @qualified_path.map(&.dup)
    end
  end

  class ProjectNativeInstanceSourceSelectionRefused < ProjectNativeInstanceSourceSelection
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
    end
  end

  # Pure arbitration over one sealed source closure. It only recognizes a
  # receiver `.new` whose exact path names a class declaration in that closure;
  # semantic admission and all profile/runtime work remain downstream.
  class ProjectNativeInstanceSourceSelector
    def self.select(
      origins : ProjectSourceOrigins,
      budget : ScalarCompileBudget = ScalarCompileBudget.new,
    ) : ProjectNativeInstanceSourceSelection
      unless origins.class == ProjectSourceOrigins
        return refused(NativeDiagnosticCode::InvalidScalarTree, "instance selection requires an exact sealed source closure")
      end

      return ProjectNativeInstanceSourceSelectionNotSelected.new if origins.adamas_modules?
      declared_classes = Set(String).new
      origins.origins.each do |origin|
        top_level_refs(origin).each do |ref|
          node = origin.tree.resolve(ref)
          next unless node.kind.class_def? || node.kind.module_def?
          collect_nominals(origin, node, [] of String, declared_classes, budget)
        end
      end

      root = origins.root_origin
      top_level_refs(root).each do |ref|
        node = root.tree.resolve(ref)
        next if declaration_or_require?(node)
        if candidate = find_constructor_candidate(root, ref, declared_classes, budget)
          return candidate
        end
      end
      ProjectNativeInstanceSourceSelectionNotSelected.new
    rescue ex : ScalarBudgetExceeded
      ProjectNativeInstanceSourceSelectionRefused.new(NativeDiagnostic.new(
        NativeDiagnosticCode::BudgetExceeded,
        "instance source selection exceeded its shared parser budget",
        ex.range,
      ))
    rescue ex : ArgumentError | IndexError | OverflowError
      refused(NativeDiagnosticCode::InvalidScalarTree, "instance source selection could not validate the sealed syntax owners")
    end

    private def self.collect_nominals(
      origin : ProjectSourceOrigin,
      declaration : SyntaxNode,
      parent_path : Array(String),
      classes : Set(String),
      budget : ScalarCompileBudget,
    ) : Nil
      tree = origin.tree
      budget.consume!(declaration.span)
      path_ref = declaration.children.first?
      return unless path_ref
      path_node = tree.resolve(path_ref.not_nil!)
      path = path_names(tree, path_node)
      return unless path
      canonical = path_node.path_is_absolute ? path.not_nil! : parent_path + path.not_nil!
      classes << path_key(canonical) if declaration.kind.class_def?

      body_ref = declaration.children.last?
      return unless body_ref
      body = tree.resolve(body_ref.not_nil!)
      return unless body.kind.nominal_body?
      body.children.each do |member_ref|
        member = tree.resolve(member_ref)
        next unless member.kind.class_def? || member.kind.module_def?
        collect_nominals(origin, member, canonical, classes, budget)
      end
    end

    private def self.find_constructor_candidate(
      origin : ProjectSourceOrigin,
      root_ref : NodeRef,
      declared_classes : Set(String),
      budget : ScalarCompileBudget,
    ) : ProjectNativeInstanceSourceSelectionSelected?
      tree = origin.tree
      pending = [root_ref]
      until pending.empty?
        ref = pending.pop
        node = tree.resolve(ref)
        budget.consume!(node.span)
        if node.kind.call? && node.name == "new"
          if roles = node.receiver_argument_children
            if receiver_ref = roles[0]
              if names = receiver_path_names(tree, tree.resolve(receiver_ref))
                key = path_key(names)
                if declared_classes.includes?(key)
                  return ProjectNativeInstanceSourceSelectionSelected.issue(origin.ref(node.ref), names)
                end
              end
            end
          end
        end
        next if declaration_or_require?(node)
        pending.concat(node.children.reverse)
      end
      nil
    end

    private def self.receiver_path_names(tree : SyntaxTree, node : SyntaxNode) : Array(String)?
      if node.kind.path?
        return path_names(tree, node)
      elsif node.kind.generic_application?
        base = node.children.first?.try { |ref| tree.resolve(ref) }
        return base.try { |candidate| receiver_path_names(tree, candidate) }
      elsif node.kind.expressions_paren? && node.children.size == 1
        inner = tree.resolve(node.children.first)
        return receiver_path_names(tree, inner)
      end
      nil
    rescue ArgumentError | IndexError
      nil
    end

    private def self.path_names(tree : SyntaxTree, node : SyntaxNode) : Array(String)?
      return nil unless node.kind.path? && !node.children.empty?
      names = node.children.map do |ref|
        segment = tree.resolve(ref)
        return nil unless segment.kind.path_segment? && segment.name && !segment.name.not_nil!.empty?
        String.new(segment.name.not_nil!.to_slice)
      end
      names
    rescue ArgumentError | IndexError
      nil
    end

    private def self.top_level_refs(origin : ProjectSourceOrigin) : Array(NodeRef)
      root = origin.tree.resolve(origin.tree.root)
      if root.kind.nop?
        [] of NodeRef
      elsif root.kind.expressions?
        root.children
      else
        [root.ref]
      end
    end

    private def self.declaration_or_require?(node : SyntaxNode) : Bool
      node.kind.function_def? || node.kind.method_def? || node.kind.class_def? || node.kind.module_def? || node.kind.require?
    end

    private def self.path_key(path : Array(String)) : String
      path.join("::")
    end

    private def self.refused(code : NativeDiagnosticCode, message : String) : ProjectNativeInstanceSourceSelectionRefused
      ProjectNativeInstanceSourceSelectionRefused.new(NativeDiagnostic.new(code, message))
    end
  end
end
