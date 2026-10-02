require "set"

module AdamasV2
  class ScalarCompileBudget
    MAX_ITEMS = 100_000

    @used : Int32

    def initialize
      @used = 0
    end

    def consume!(span : SourceSpan, count : Int32 = 1) : Nil
      raise ArgumentError.new("compile budget count must be positive") if count <= 0
      raise ScalarBudgetExceeded.new(span) unless @used <= MAX_ITEMS - count

      @used += count
    end

    def used : Int32
      @used
    end
  end

  class ScalarBudgetExceeded < Exception
    getter range : SourceSpan

    def initialize(@range : SourceSpan)
      super("aggregate scalar function compilation budget exceeded")
    end
  end

  class ScalarCallResolutionError < Exception
    getter diagnostic : NativeDiagnostic

    def initialize(@diagnostic : NativeDiagnostic)
      super(@diagnostic.message)
    end
  end

  class ScalarParameter
    getter name : String
    getter value_type : ScalarValueType
    getter name_span : SourceSpan
    getter syntax_ref : NodeRef

    def initialize(@name : String, @value_type : ScalarValueType, @name_span : SourceSpan, @syntax_ref : NodeRef)
      raise ArgumentError.new("scalar parameter name cannot be empty") if @name.empty?
      raise ArgumentError.new("scalar parameter cannot have NoValue type") if @value_type.no_value?
    end
  end

  class ScalarResolvedCall
    getter reference : FunctionRef
    getter result_type : ScalarValueType

    @parameter_types : Array(ScalarValueType)

    def initialize(@reference : FunctionRef, parameter_types : Array(ScalarValueType), @result_type : ScalarValueType)
      @parameter_types = parameter_types.dup
      raise ArgumentError.new("function call result type must carry a value") if @result_type.no_value?
      raise ArgumentError.new("function parameter types must carry values") if @parameter_types.any?(&.no_value?)
    end

    def parameter_types : Array(ScalarValueType)
      @parameter_types.dup
    end
  end

  abstract class ScalarCallResolver
    abstract def resolve(name : String, argument_count : Int32, span : SourceSpan) : ScalarResolvedCall
  end

  class ScalarFunction
    getter reference : FunctionRef
    getter name : String
    getter name_span : SourceSpan
    getter definition_span : SourceSpan
    getter result_type : ScalarValueType
    getter body : ScalarTree
    getter definition_ref : NodeRef

    def initialize(
      @reference : FunctionRef,
      @name : String,
      @name_span : SourceSpan,
      @definition_span : SourceSpan,
      parameters : Array(ScalarParameter),
      @result_type : ScalarValueType,
      @body : ScalarTree,
      @definition_ref : NodeRef,
    )
      @parameters = parameters.dup
      raise ArgumentError.new("scalar function name cannot be empty") if @name.empty?
      raise ArgumentError.new("scalar function result type must carry a value") if @result_type.no_value?
    end

    def parameters : Array(ScalarParameter)
      @parameters.dup
    end
  end

  # A fully typed, immutable source program. Raw declarations and unresolved
  # signatures never cross this publication boundary.
  class ScalarProgram
    getter revision : SourceRevision
    getter syntax_tree : SyntaxTree
    getter main : ScalarTree
    getter owner : FunctionProgramOwner

    @functions : Array(ScalarFunction)
    @syntax_node_count : Int64

    def initialize(
      @revision : SourceRevision,
      @syntax_tree : SyntaxTree,
      @main : ScalarTree,
      @owner : FunctionProgramOwner,
      functions : Array(ScalarFunction),
    )
      @functions = functions.dup
      @syntax_node_count = @syntax_tree.nodes.size.to_i64
      validate!
    end

    def functions : Array(ScalarFunction)
      @functions.dup
    end

    def resolve(reference : FunctionRef) : ScalarFunction
      reference.validate_for!(@owner, @functions.size.to_i64)
      function = @functions[reference.slot.to_i32]
      unless function.reference == reference
        raise ArgumentError.new("function table entry does not match its reference")
      end
      function
    end

    def validate! : Nil
      raise ArgumentError.new("scalar program source must have valid UTF-8") unless @revision.valid_utf8?
      unless @syntax_tree.revision.id == @revision.id && @main.revision.id == @revision.id
        raise ArgumentError.new("scalar program trees must use its source revision")
      end
      raise ArgumentError.new("function count exceeds supported indexing") if @functions.size > Int32::MAX

      arenas = Set(ArenaId).new
      unless arenas.add?(@main.arena_id)
        raise ArgumentError.new("scalar program trees must have distinct arenas")
      end
      top_level_refs = all_top_level_refs
      top_level_function_refs = Set(NodeRef).new(top_level_refs.select do |ref|
        @syntax_tree.resolve(ref).kind.function_def?
      end)
      seen_function_names = Set(String).new
      seen_definition_refs = Set(NodeRef).new
      validate_sequence_source!(@main, main_statement_refs)

      @functions.each_with_index do |function, slot|
        function.reference.validate_for!(@owner, @functions.size.to_i64)
        unless function.reference.slot == slot.to_i64
          raise ArgumentError.new("function table slots must be contiguous and ordered")
        end
        unless seen_function_names.add?(function.name) && seen_definition_refs.add?(function.definition_ref)
          raise ArgumentError.new("typed function names and source definitions must be unique")
        end
        unless function.name_span.start_byte >= function.definition_span.start_byte &&
               function.name_span.end_byte <= function.definition_span.end_byte
          raise ArgumentError.new("function name span must be within its definition")
        end
        function.name_span.validate_for!(@revision)
        function.definition_span.validate_for!(@revision)
        unless top_level_function_refs.includes?(function.definition_ref)
          raise ArgumentError.new("typed function must refer to a top-level source definition")
        end
        unless function.body.revision.id == @revision.id && arenas.add?(function.body.arena_id)
          raise ArgumentError.new("function bodies must use distinct arenas on the program revision")
        end

        definition = @syntax_tree.resolve(function.definition_ref)
        unless definition.kind.function_def? && definition.name == function.name &&
               same_span?(definition.span, function.definition_span) &&
               same_span?(definition.name_span.not_nil!, function.name_span)
          raise ArgumentError.new("function record does not match its source definition")
        end
        validate_signature!(function, definition)
        validate_parameter_prefix!(function)
        validate_function_body_source!(function, definition)
        unless function.body.result_type == function.result_type
          raise ArgumentError.new("function body result type differs from its declaration")
        end
      end

      validate_calls!(@main)
      @functions.each { |function| validate_calls!(function.body) }
    end

    private def validate_signature!(function : ScalarFunction, definition : SyntaxNode) : Nil
      definition_children = definition.children
      unless definition.kind.function_def? && definition_children.size == 2
        raise ArgumentError.new("typed function source has an invalid definition shape")
      end
      signature = @syntax_tree.resolve(definition_children[0])
      signature_children = signature.children
      parameters = function.parameters
      unless signature.kind.function_signature? && signature_children.size == parameters.size + 1
        raise ArgumentError.new("function signature shape differs from its typed record")
      end

      parameters.each_with_index do |parameter, index|
        parameter.name_span.validate_for!(@revision)
        parameter.syntax_ref.validate_for!(@syntax_tree.arena_id, @syntax_node_count)
        syntax_parameter = @syntax_tree.resolve(signature_children[index])
        syntax_type = @syntax_tree.resolve(syntax_parameter.children.first)
        unless syntax_parameter.kind.parameter? && syntax_parameter.name == parameter.name &&
               same_span?(syntax_parameter.name_span.not_nil!, parameter.name_span) &&
               scalar_source_type_matches?(syntax_type, parameter.value_type) &&
               syntax_parameter.ref == parameter.syntax_ref
          raise ArgumentError.new("typed parameter does not match its source signature")
        end
      end

      result_syntax = @syntax_tree.resolve(signature_children.last)
      unless scalar_source_type_matches?(result_syntax, function.result_type)
        raise ArgumentError.new("typed result does not match its source signature")
      end
    end

    private def scalar_source_type_matches?(syntax_type : SyntaxNode, expected : ScalarValueType) : Bool
      expected_name = expected.to_s
      return syntax_type.value == expected_name if syntax_type.kind.type_name?
      return false unless syntax_type.kind.path? && !syntax_type.path_is_absolute

      segments = syntax_type.children
      return false unless segments.size == 1

      segment = @syntax_tree.resolve(segments.first)
      segment.kind.path_segment? && segment.name == expected_name
    end

    private def validate_parameter_prefix!(function : ScalarFunction) : Nil
      names = function.body.local_names
      types = function.body.local_types
      count = function.parameters.size
      unless names.size == types.size && names.size == function.body.local_count && names.size >= count
        raise ArgumentError.new("function body local metadata is incomplete")
      end
      parameters = function.parameters
      parameters.each_with_index do |parameter, index|
        unless names[index] == parameter.name && types[index] == parameter.value_type
          raise ArgumentError.new("function parameter slots must match the ordered signature")
        end
      end
    end

    private def validate_calls!(tree : ScalarTree) : Nil
      syntax_count = @syntax_node_count
      tree.nodes.each do |node|
        next unless node.kind.function_call?

        reference = node.function_ref || raise ArgumentError.new("FunctionCall has no target reference")
        target = resolve(reference) # owner and bounds are checked before table access
        unless node.name == target.name && node.call_result_type == target.result_type
          raise ArgumentError.new("FunctionCall name or result hint differs from its target")
        end
        syntax_ref = node.function_syntax_ref || raise ArgumentError.new("FunctionCall has no source call reference")
        syntax_ref.validate_for!(@syntax_tree.arena_id, syntax_count)
        syntax_call = @syntax_tree.resolve(syntax_ref)
        name_span = node.function_name_span || raise ArgumentError.new("FunctionCall has no source name span")
        name_span.validate_for!(@revision)
        syntax_name_span = syntax_call.name_span
        call_form = syntax_call.call_form
        unless syntax_call.kind.call? && call_form && call_form.parenthesized_direct? &&
               syntax_call.name == node.name && syntax_name_span && same_span?(syntax_name_span, name_span) &&
               same_span?(syntax_call.span, node.span)
          raise ArgumentError.new("FunctionCall does not match its parenthesized source call")
        end
        arguments = node.children
        syntax_arguments = syntax_call.children
        target_parameters = target.parameters
        unless arguments.size == target_parameters.size && syntax_arguments.size == arguments.size
          raise ArgumentError.new("FunctionCall argument count differs from its target")
        end
        arguments.each_with_index do |argument, index|
          ir_argument = tree.resolve(argument)
          syntax_argument = @syntax_tree.resolve(syntax_arguments[index])
          unless same_span?(ir_argument.span, syntax_argument.span) &&
                 tree.value_type(argument) == target_parameters[index].value_type
            raise ArgumentError.new("FunctionCall argument type differs from its target")
          end
        end
      end
    end

    private def main_statement_refs : Array(NodeRef)
      all_top_level_refs.reject do |ref|
        @syntax_tree.resolve(ref).kind.function_def?
      end
    end

    private def all_top_level_refs : Array(NodeRef)
      root = @syntax_tree.resolve(@syntax_tree.root)
      root.kind.nop? ? [] of NodeRef : root.kind.expressions? ? root.children : [@syntax_tree.root]
    end

    private def validate_function_body_source!(function : ScalarFunction, definition : SyntaxNode) : Nil
      definition_children = definition.children
      unless definition_children.size == 2
        raise ArgumentError.new("typed function source has an invalid definition shape")
      end
      body = @syntax_tree.resolve(definition_children[1])
      unless body.kind.function_body?
        raise ArgumentError.new("typed function source does not contain a FunctionBody")
      end

      expression_refs = body.children.flat_map do |ref|
        expression = @syntax_tree.resolve(ref)
        expression.kind.expressions? ? expression.children : [ref]
      end
      validate_sequence_source!(function.body, expression_refs)
    end

    private def validate_sequence_source!(tree : ScalarTree, source_refs : Array(NodeRef)) : Nil
      root = tree.resolve(tree.root)
      unless root.kind.sequence?
        raise ArgumentError.new("scalar program body root must be a Sequence")
      end

      children = root.children
      unless children.size == source_refs.size
        raise ArgumentError.new("scalar Sequence children differ from its executable source forms")
      end

      source_refs.each_with_index do |source_ref, index|
        source_node = @syntax_tree.resolve(source_ref)
        scalar_node = tree.resolve(children[index])
        unless same_span?(source_node.span, scalar_node.span)
          raise ArgumentError.new("scalar Sequence child span does not match its executable source form")
        end
      end

      expected_start, expected_end = if source_refs.empty?
                                       {0_i64, 0_i64}
                                     else
                                       first = @syntax_tree.resolve(source_refs.first).span
                                       last = @syntax_tree.resolve(source_refs.last).span
                                       {first.start_byte, last.end_byte}
                                     end
      unless root.span.start_byte == expected_start && root.span.end_byte == expected_end
        raise ArgumentError.new("scalar Sequence span does not match its executable source forms")
      end
    end

    private def same_span?(left : SourceSpan, right : SourceSpan) : Bool
      left.start_byte == right.start_byte && left.end_byte == right.end_byte
    end
  end

  class ScalarProgramLoweringResult
    getter program : ScalarProgram?
    getter diagnostic : NativeDiagnostic?

    def initialize(@program : ScalarProgram?, @diagnostic : NativeDiagnostic?)
      raise ArgumentError.new("program lowering requires exactly one outcome") if @program.nil? == @diagnostic.nil?
    end

    def success? : Bool
      !@program.nil?
    end
  end
end
