# Syntax-only wrapper; the six source lines inside the method are byte-identical to the recorded excerpt.
class ScalarFunctionLoweringConditionWitness
  def lower
      if parse_result = @parse_result
        unless parse_result.class == ParseResult && parse_result.status.complete? && parse_result.issue.nil? &&
               parse_result.revision.same?(@revision) && parse_result.tree.try(&.same?(@syntax_tree)) == true
          return failure(NativeDiagnosticCode::InvalidScalarTree, "parse result must own the exact source revision and syntax tree")
        end
      end
  end
end
