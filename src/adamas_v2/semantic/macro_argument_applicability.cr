module AdamasV2
  # The external spelling and default status of one locked Crystal macro formal.
  # Strings are copied on entry and access so profile tables stay immutable.
  struct MacroArgumentParameter
    @external_name : String
    @has_default : Bool

    def initialize(external_name : String, @has_default : Bool = false)
      @external_name = String.new(external_name.to_slice)
    end

    def external_name : String
      String.new(@external_name.to_slice)
    end

    def has_default? : Bool
      @has_default
    end
  end

  # A source-independent copy of the fields consumed by Crystal Macro#matches?.
  # The block flag is intentionally absent: Pin's matcher does not inspect it.
  class MacroArgumentSignature
    @parameters : Array(MacroArgumentParameter)
    @splat_index : Int32?
    @double_splat : Bool

    def initialize(parameters : Array(MacroArgumentParameter), splat_index : Int32? = nil, @double_splat : Bool = false)
      if index = splat_index
        raise ArgumentError.new("macro splat index is outside its formal list") unless index >= 0 && index < parameters.size
      end
      @parameters = parameters.map do |parameter|
        MacroArgumentParameter.new(parameter.external_name, parameter.has_default?)
      end
      @splat_index = splat_index
    end

    def matches?(positional_count : Int32, named_external_names : Array(String)?) : Bool
      MacroArgumentApplicability.matches?(@parameters, @splat_index, @double_splat, positional_count, named_external_names)
    end
  end

  # Pure equivalent of the pinned Crystal 1.21.1 Macro#matches? argument rules.
  # It decides only whether a local macro signature can match; lookup order and
  # source ownership belong to the caller. Nil and an empty named list differ.
  module MacroArgumentApplicability
    extend self

    def matches?(
      parameters : Array(MacroArgumentParameter),
      splat_index : Int32?,
      double_splat : Bool,
      positional_count : Int32,
      named_external_names : Array(String)?,
    ) : Bool
      return false if positional_count < 0

      parameter_count = parameters.size
      minimum = parameters.index(&.has_default?) || parameter_count
      maximum = parameter_count

      if index = splat_index
        if parameters[index].external_name.empty?
          minimum = maximum = index
        else
          minimum -= 1
          maximum = Int32::MAX
        end
      end

      if index = splat_index
        if parameter_count > index + 1 && named_external_names.nil?
          return false unless (index + 1...parameter_count).all? { |i| parameters[i].has_default? }
        end
      end

      return false if positional_count > maximum

      mandatory = named_external_names ? Array(Bool).new(parameter_count, false) : nil
      if named_external_names.nil? && positional_count < minimum
        return false
      end

      # Splat.match marks only fixed formals before the splat and the splat
      # formal itself. Positional tail values never satisfy later named formals.
      fixed_count = splat_index || parameter_count
      [positional_count, fixed_count].min.times do |index|
        mandatory[index] = true if mandatory
      end
      if index = splat_index
        if positional_count > index
          mandatory[index] = true if mandatory
        end
      end

      named_external_names.try &.each do |external_name|
        found_index = parameters.index { |parameter| parameter.external_name == external_name }
        if found_index
          if found_index == splat_index
            return false
          end

          if mandatory
            return false if mandatory[found_index]
            mandatory[found_index] = true
          else
            return false if found_index < positional_count
          end
        else
          next if double_splat
          return false
        end
      end

      if mandatory
        parameters.each_with_index do |parameter, index|
          if index != splat_index && !parameter.has_default? && !mandatory[index]
            return false
          end
        end
      end

      true
    end
  end
end
