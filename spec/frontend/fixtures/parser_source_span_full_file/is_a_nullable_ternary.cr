class IsANullableTernary
  def nullable_type(value : Object) : Bool
    value.is_a?(Item?) ? true : false
  end
end
