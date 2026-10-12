class NamedCallReceiverVariantsProbe
  def inspect(component_path)
    callbacks.each do
      file.info?(component_path, follow_symlinks: false)
    end
    callbacks.select(component_path).each do
      @file.info?(component_path, follow_symlinks: true)
    end
  end
end
