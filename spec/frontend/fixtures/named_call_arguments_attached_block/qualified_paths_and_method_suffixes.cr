module ::Tools::Handlers
  protected def inspect?(component_path)
    callbacks.each do
      ::File.info?(component_path, follow_symlinks: false)
    end
  end

  protected def inspect!(component_path)
    callbacks.each(component_path) do
      ::File.info?(component_path, follow_symlinks: true)
    end
  end
end
