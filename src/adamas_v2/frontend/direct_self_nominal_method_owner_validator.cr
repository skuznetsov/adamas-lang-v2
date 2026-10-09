module AdamasV2
  # Keeps IsAPredicate's authored direct-self owner route narrower than the
  # receiver Generic annotation route. Generic, Union, and Grouped signatures
  # remain inadmissible here.
  private class DirectSelfNominalMethodOwnerValidator
    def initialize(@nodes : Array(SyntaxNode), @layout : SyntaxSourceLayout)
    end

    def valid?(method_index : Int32, parents : Array(Int32)) : Bool
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact
      DirectSelfNominalMethodSignaturePolicy.valid?(@nodes[fact.signature_index]) do |ref|
        if ref.index < 0 || ref.index >= @nodes.size
          nil
        else
          @nodes[ref.index.to_i32]?
        end
      end
    end

    def valid_for_case?(method_index : Int32, parents : Array(Int32)) : Bool
      fact = DirectSelfNominalMethodOwnerFact.authenticate(@nodes, @layout, method_index, parents)
      return false unless fact
      DirectSelfNominalMethodSignaturePolicy.valid_for_case?(@nodes[fact.signature_index]) do |ref|
        if ref.index < 0 || ref.index >= @nodes.size
          nil
        else
          @nodes[ref.index.to_i32]?
        end
      end
    end
  end
end
