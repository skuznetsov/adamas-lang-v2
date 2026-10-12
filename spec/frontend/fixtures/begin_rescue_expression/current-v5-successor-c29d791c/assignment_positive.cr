module AdamasV2
  class LocalRequireResolver
    private def validate_source_path(path : String) : LocalRequirePathResult
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if path.includes?('\0')
      path_value = Path.new(path)
      unless path_value.absolute? && path_value.normalize.to_s == path && path.ends_with?(".cr") && within_root?(path_value)
        return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath)
      end

      components = path_value.parents
      components << path_value
      components.each_with_index do |component, index|
        component_path = component.to_s
        info = begin
          File.info?(component_path, follow_symlinks: false)
        rescue ex : File::NotFoundError
          return LocalRequirePathFailure.new(LocalRequireResolution::Missing)
        rescue ex : File::Error | IO::Error
          return LocalRequirePathFailure.new(LocalRequireResolution::CaptureFailure)
        end
        return LocalRequirePathFailure.new(LocalRequireResolution::Missing) unless info
        return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if info.symlink?
        leaf = index == components.size - 1
        if leaf
          return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) unless info.file?
        else
          return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) unless info.directory?
        end
      end
      return LocalRequirePathFailure.new(LocalRequireResolution::Missing) unless File.realpath(path) == path
      LocalRequireTarget.new(path)
    end

    # Fixture-only body reduction: retain a following real member and its source signature.
    private def within_root?(path : Path) : Bool
      false
    end
  end
end
