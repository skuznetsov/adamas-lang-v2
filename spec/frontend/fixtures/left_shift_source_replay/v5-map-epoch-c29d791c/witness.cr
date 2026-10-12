class LeftShiftCallProbe
  def append(path_value)
      components = path_value.parents
      components << path_value
  end
end
