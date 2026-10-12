module MultipleAttachedNamedCallProbe
  def inspect(component_path, file)
    components.each do |component|
      decode(key: component)
    end
    paths.each do |path|
      File.info?(component_path, follow_symlinks: false)
    end
  end
end
