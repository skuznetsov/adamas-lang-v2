module AdamasV2
  # The proposed native scalar slice supports only these three local update
  # operators. This helper owns spellings and intrinsic names, not parser
  # admission or local/type policy.
  enum ScalarLocalOpAssignmentOperator
    Add
    Subtract
    Multiply
  end

  module ScalarLocalOpAssignmentPlan
    def self.from_stem(stem : String) : ScalarLocalOpAssignmentOperator?
      case stem
      when "+" then ScalarLocalOpAssignmentOperator::Add
      when "-" then ScalarLocalOpAssignmentOperator::Subtract
      when "*" then ScalarLocalOpAssignmentOperator::Multiply
      else          nil
      end
    end

    def self.spelling(operator : ScalarLocalOpAssignmentOperator) : String
      case operator
      when .add?      then "+="
      when .subtract? then "-="
      when .multiply? then "*="
      else                 raise ArgumentError.new("unknown local operator-assignment operator")
      end
    end

    def self.intrinsic(operator : ScalarLocalOpAssignmentOperator) : String
      case operator
      when .add?      then "sadd"
      when .subtract? then "ssub"
      when .multiply? then "smul"
      else                 raise ArgumentError.new("unknown local operator-assignment operator")
      end
    end
  end
end
