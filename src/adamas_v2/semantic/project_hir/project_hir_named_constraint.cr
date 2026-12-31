require "./project_hir_formal_shape"
require "./project_hir_contract_members"

module AdamasV2
  # G4d is a closed declaration check. There are no call-site types in
  # this pass. In particular, substituting a concrete type cannot rerun
  # helper overload resolution or add an operation to the generic body.
  class ProjectHirNamedConstraint
    alias Handle = ProjectHirNodeHandle
    alias Issue = ProjectHirConstraintIssue
    alias Reason = ProjectHirFormalNotApplicableReason
    alias Nominal = ProjectHirSourceRootTypeKey
    alias Member = ProjectHirContractMember
    alias Selection = ProjectHirConstraintCall

    MAX_DEPTH  = 32
    MAX_OWNERS = 64

    private class Refused < Exception
      getter issue : Issue

      def initialize(@issue : Issue)
        super(issue.message)
      end
    end

    record Conformance, owner : Handle, implementations : Hash(ProjectNominalNodeRef, Handle), subclass : Handle?

    class Checked
      getter contract : Nominal

      def initialize(@bound : ProjectHirNamedBound, @contract : Nominal, @declaration : Handle,
                     @calls : Array(Selection), @owners : Hash(Nominal, Conformance))
      end

      def subclass_of(type : ProjectHirTypeKey) : Handle?
        @owners[type]?.try(&.subclass) if type.is_a?(Nominal) && type.class == Nominal
      end

      def evidence_for(type : ProjectHirTypeKey) : ProjectHirConstraintEvidence?
        return nil unless type.is_a?(Nominal) && type.class == Nominal && (proof = @owners[type]?) && !proof.subclass
        calls = @calls.map do |call|
          Selection.new(call.source, call.selected, proof.implementations[call.selected.source_ref]?)
        end
        ProjectHirConstraintEvidence.new(@bound.clause, @declaration, proof.owner, @bound.position, calls)
      end
    end

    # The optional return is for an unowned or unconstrained declaration.
    # Check unused definitions through this same entry point.
    def self.check(index : ProjectCallableIndex, event : ProjectDeclarationEvent) : Checked | Issue | Nil
      return nil unless index.class == ProjectCallableIndex && index.declaration_event(event.source_ref).try(&.same?(event))
      sources = index.sources
      tree = sources.tree_for(event.source_ref.unit_key)
      return nil unless (signature = event.signature) && (last = sources.resolve(signature).children.last?) &&
                        tree.resolve(last).kind.named_constraint?
      types = ProjectHirLocalTypes.for_candidate(index, event)
      shape = ProjectHirFormalShape.from_adamas_local(event, sources, types)
      unless shape && (bound = shape.named_bound) && event.callable_owner_category.root? &&
             !event.lexical_owner && event.visibility.public? && event.receiver_category.none? &&
             shape.result_array_depth.zero? && shape.restrictions.all? { |r| r.array_depth.zero? && !r.callback_result }
        clause = sources.handle(event.source_ref.unit_key, tree, last)
        return Issue.new(Reason::InvalidContract, clause, clause, "named constraints require a closed root with bare formal inputs and result", true)
      end
      new(index, event, types, shape, bound).verify
    rescue refusal : Refused
      refusal.issue
    end

    private def initialize(@index : ProjectCallableIndex, @event : ProjectDeclarationEvent,
                           @types : ProjectHirLocalTypes, @shape : ProjectHirFormalShape, @bound : ProjectHirNamedBound)
      @sources = @index.sources
      @unit = @event.source_ref.unit_key
      @tree = @sources.tree_for(@unit)
      @checker = ProjectHirContractMembers.new(@sources, @types)
      @variables = @shape.forall_variables
      @parameters = {} of String => ProjectHirForallTypeVariableKey
      @requirements = {} of String => Member
      @calls = [] of Selection
    end

    protected def verify : Checked
      path = @tree.resolve(@sources.resolve(@bound.clause).children.last)
      type = @types.resolve_root_annotation(handle(path))
      unless type.is_a?(Nominal) && (declaration = @types.declaration_for(type))
        refuse(Reason::InvalidContract, path, "expected one public root contract for '#{name_of(path)}'")
      end
      owner = @sources.resolve(declaration)
      body = @tree.resolve(owner.children.last)
      unless owner.is_abstract && !owner.is_struct && owner.children.size == 2 &&
             body.kind.nominal_body? && !body.children.empty?
        refuse(Reason::InvalidContract, owner, "'#{type}' must be an abstract class with direct method requirements")
      end
      if body.children.size > ProjectHirContractMembers::MAX_MEMBERS
        excess = @tree.resolve(body.children[ProjectHirContractMembers::MAX_MEMBERS])
        refuse(Reason::InvalidContract, excess, "too many requirements in '#{type}'", true)
      end
      body.children.each do |ref|
        node = @tree.resolve(ref)
        member = @checker.requirement(handle(node))
        unless member && !@requirements.has_key?(member.name)
          refuse(Reason::InvalidContract, node, "expected a unique public abstract instance signature in '#{type}'")
        end
        @requirements[member.name] = member
      end

      check_body(type)
      owners = check_owners(type)
      Checked.new(@bound, type, declaration, @calls, owners)
    end

    # Direct inheritance is the only conformance declaration in this
    # profile. Validate every claim, including unused methods and owners.
    private def check_owners(contract : Nominal) : Hash(Nominal, Conformance)
      owners = {} of Nominal => Conformance
      # A value typed as a non-leaf class could dispatch to an override.
      # Inspect all parent edges, including classes declared after the use.
      subclasses = {} of String => Handle
      claims = [] of SyntaxNode
      @tree.nodes.each do |node|
        next unless node.kind.class_def? && node.children.size >= 3
        parent = @tree.resolve(node.children[-2])
        next if parent.kind.type_parameter_list?
        unless name = name_of(parent)
          refuse(Reason::InvalidImplementation, parent, "cannot verify a non-local superclass in a named constraint", true)
        end
        subclasses[name] ||= handle(node)
        claims << node if name == contract.printable_name
      end
      claims.each do |node|
        parent = @tree.resolve(node.children[-2])
        key = @types.resolve_root_annotation(handle(@tree.resolve(node.children.first)))
        unless node.children.size == 3 && !node.is_abstract && !node.is_struct && key.is_a?(Nominal) &&
               @types.declaration_for(key).try(&.source_ref) == handle(node).source_ref &&
               @types.resolve_root_annotation(handle(parent)) == contract && !owners.has_key?(key)
          refuse(Reason::InvalidImplementation, node, "conformance to '#{contract}' requires a unique concrete type owner")
        end
        refuse(Reason::InvalidImplementation, node, "too many conformance declarations", true) if owners.size >= MAX_OWNERS
        implementations = {} of ProjectNominalNodeRef => Handle
        @tree.resolve(node.children.last).children.each do |child|
          method = @tree.resolve(child)
          unless method.kind.method_def?
            refuse(Reason::InvalidImplementation, method, "expected a direct public instance definition on '#{key}'")
          end
          next unless member = @requirements[method.name]?
          implementation = handle(method)
          if implementations.has_key?(member.declaration.source_ref) || !@checker.implementation?(member, implementation, key)
            refuse(Reason::InvalidImplementation, method, "expected exactly one checked implementation of '#{contract}.#{member.name}' on '#{key}'")
          end
          implementations[member.declaration.source_ref] = implementation
        end
        @requirements.each_value do |member|
          unless implementations.has_key?(member.declaration.source_ref)
            refuse(Reason::InvalidImplementation, node, "'#{key}' is missing '#{contract}.#{member.name}'")
          end
        end
        owners[key] = Conformance.new(handle(node), implementations, subclasses[key.printable_name]?)
      end
      owners
    end

    private def check_body(contract : Nominal) : Nil
      signature = @sources.resolve(@event.signature.not_nil!)
      @shape.parameter_positions.each_with_index do |position, i|
        node = @tree.resolve(signature.children[i])
        name = node.name
        refuse(Reason::InvalidConstraintBody, node, "expected distinct named parameters") unless name && !@parameters.has_key?(name)
        @parameters[name] = @variables[position]
      end
      body = @tree.resolve(@sources.resolve(@event.declaration).children.last)
      unless body.kind.method_body? && body.children.size == 1
        refuse(Reason::InvalidConstraintBody, body, "expected one constrained result expression", true)
      end
      expression = @tree.resolve(body.children.first)
      if expression.kind.return? && expression.children.size == 1
        expression = @tree.resolve(expression.children.first)
      end
      position = @shape.result_position.not_nil!
      unless synthesize(expression, contract, 0) == @variables[position]
        refuse(Reason::InvalidConstraintBody, expression, "result must have the declared formal type #{@shape.formal_name(position)}")
      end
    end

    private def synthesize(node : SyntaxNode, contract : Nominal, depth : Int32) : ProjectHirTypeKey
      refuse(Reason::InvalidConstraintBody, node, "constrained expression depth exceeded", true) if depth >= MAX_DEPTH
      children = node.children.map { |ref| @tree.resolve(ref) }
      if node.kind.var? && (var = @parameters[node.name]?)
        return var
      elsif node.kind.if? && children.size == 3
        test, yes, no = children
        unless synthesize(test, contract, depth + 1) == primitive(ProjectHirPrimitiveType::Bool)
          refuse(Reason::InvalidConstraintBody, test, "expected a Bool condition")
        end
        result = synthesize(yes, contract, depth + 1)
        unless result == synthesize(no, contract, depth + 1)
          refuse(Reason::InvalidConstraintBody, no, "constrained branches have different types")
        end
        return result
      elsif node.kind.bool_literal?
        return primitive(ProjectHirPrimitiveType::Bool)
      elsif node.kind.number_literal? && node.integer_literal.try(&.int32_value)
        return primitive(ProjectHirPrimitiveType::Int32)
      elsif node.kind.call? && (name = node.name)
        receiver = @variables[@bound.position]
        if node.call_form.try(&.receiver_parenthesized?)
          member = @requirements[name]?
          unless member && !children.empty? && synthesize(children.first, contract, depth + 1) == receiver
            refuse(Reason::UndeclaredOperation, node, "'#{name}' is not available under the declared '#{contract}' constraint")
          end
          input = member.input
          unless children.size == (input ? 2 : 1) && (!input || synthesize(children.last, contract, depth + 1) == project(input))
            refuse(Reason::InvalidConstraintBody, node, "arguments do not match '#{contract}.#{name}'")
          end
          @calls << Selection.new(handle(node), member.declaration, nil)
          return project(member.result)
        elsif node.call_form.try(&.parenthesized_direct?) && children.size == 1 &&
              synthesize(children.first, contract, depth + 1) == receiver
          selected = helper(node, name, contract)
          @calls << Selection.new(handle(node), selected, nil)
          return primitive(ProjectHirPrimitiveType::Bool)
        end
      end
      refuse(Reason::InvalidConstraintBody, node, "unsupported constrained expression", true)
    end

    # The only ordinary overload family admitted here consists of
    # single-argument root functions. The contract has no superclass.
    # A narrower or unrelated type cannot accept the rigid parameter.
    private def helper(call : SyntaxNode, name : String, contract : Nominal) : Handle
      selected = nil
      @index.inventory.events.each do |candidate|
        next unless candidate.name == name && !candidate.lexical_owner
        signature = candidate.signature
        unless candidate.visibility.public? && candidate.receiver_category.none? && signature &&
               candidate.declaration_kind.function? && !candidate.generic_callable? &&
               (parts = @sources.resolve(signature).children).size == 2 &&
               (parameter = @tree.resolve(parts.first)).kind.parameter? && parameter.children.size == 1 &&
               (input = @types.resolve_root_annotation(handle(@tree.resolve(parameter.children.first))))
          refuse(Reason::InvalidConstraintBody, call, "unsupported overload of '#{name}'", true)
        end
        next unless input == contract
        unless !selected && @checker.helper?(candidate.declaration, contract)
          refuse(Reason::UndeclaredOperation, call, "expected one checked '#{name}(#{contract})' overload")
        end
        selected = candidate.declaration
      end
      selected || refuse(Reason::UndeclaredOperation, call, "no '#{name}(#{contract})' overload under the declared constraint")
    end

    private def project(type : ProjectHirContractType) : ProjectHirTypeKey
      case type
      in .receiver? then @variables[@bound.position]
      in .bool?     then primitive(ProjectHirPrimitiveType::Bool)
      in .int32?    then primitive(ProjectHirPrimitiveType::Int32)
      end
    end

    private def primitive(kind : ProjectHirPrimitiveType) : ProjectHirPrimitiveTypeKey
      key = ProjectHirPrimitiveTypeKey.new(kind)
      refuse(Reason::InvalidContract, @sources.resolve(@bound.clause), "shadowed primitive '#{kind}'", true) unless @types.valid?(key)
      key
    end

    private def handle(node : SyntaxNode) : Handle
      @sources.handle(@unit, @tree, node.ref)
    end

    private def name_of(path : SyntaxNode) : String?
      CallableTypeFormals.bare_name(@tree, path)
    end

    private def refuse(reason : Reason, node : SyntaxNode, message : String, unsupported = false) : NoReturn
      raise Refused.new(Issue.new(reason, @bound.clause, handle(node), message, unsupported))
    end
  end
end
