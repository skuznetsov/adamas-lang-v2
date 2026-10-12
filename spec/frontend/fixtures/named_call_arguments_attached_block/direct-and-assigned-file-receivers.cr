class AttachedNamedCallProbe
  private def inspect(component_path, file)
    prepare
    callbacks.each_with_index() do |component, index|
      File.info?(component_path, follow_symlinks: false)
      result = file.info?(component_path, follow_symlinks: true)
    end
    finish
  end
end
