module AdamasV2
  class LocalRequireTarget
    getter canonical_absolute_path : String

    def initialize(path : String)
      @canonical_absolute_path = String.new(path.to_slice)
    end
  end

  class LocalRequirePathFailure
    getter resolution : LocalRequireResolution

    def initialize(@resolution : LocalRequireResolution)
    end
  end

  alias LocalRequirePathResult = LocalRequireTarget | LocalRequirePathFailure

  # Resolver for the deliberately small local-relative require profile. It
  # never searches the host's Crystal installation or follows symlink paths.
  class LocalRequireResolver
    @context : SourceProviderContext

    def initialize(@context : SourceProviderContext)
    end

    def resolve(consumer_path : String, literal : String) : LocalRequirePathResult
      # Reject malformed bytes before Path/File APIs can interpret or pass
      # them to the operating system.
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if consumer_path.includes?('\0')
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if literal.includes?('\0')
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) unless literal.ascii_only?

      prefix = if literal.starts_with?("./")
                 "./"
               elsif literal.starts_with?("../")
                 "../"
               elsif literal.starts_with?("/") || literal.starts_with?("~")
                 return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath)
               else
                 return LocalRequirePathFailure.new(LocalRequireResolution::UnknownExternalDependency)
               end

      rest = literal.byte_slice(prefix.bytesize, literal.bytesize - prefix.bytesize)
      segments = rest.split('/')
      unless !segments.empty? && segments.all? { |segment| valid_segment?(segment) }
        return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath)
      end

      relative = "#{prefix}#{segments.join('/')}.cr"
      candidate = Path.new(File.join(File.dirname(consumer_path), relative)).normalize.to_s
      validate_source_path(candidate)
    end

    # The selected root follows the same canonical, confined, nonsymlink .cr
    # rule as a resolved local target.
    def validate_root(path : String) : LocalRequirePathResult
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if path.includes?('\0')
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) unless Path.new(path).absolute?
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) unless Path.new(path).normalize.to_s == path
      validate_source_path(path)
    end

    private def valid_segment?(segment : String) : Bool
      return false if segment.empty?
      segment.each_byte.all? do |byte|
        (byte >= 0x41_u8 && byte <= 0x5a_u8) ||
          (byte >= 0x61_u8 && byte <= 0x7a_u8) ||
          (byte >= 0x30_u8 && byte <= 0x39_u8) ||
          byte.in?(0x5f_u8, 0x2d_u8)
      end
    end

    private def validate_source_path(path : String) : LocalRequirePathResult
      return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath) if path.includes?('\0')
      path_value = Path.new(path)
      unless path_value.absolute? && path_value.normalize.to_s == path && path.ends_with?(".cr") && within_root?(path_value)
        return LocalRequirePathFailure.new(LocalRequireResolution::UnsupportedPath)
      end

      # Walk every absolute component, including the project root and its
      # ancestors. A canonical target can become unsafe if an ancestor is
      # replaced by a symlink after the provider context was created.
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

      begin
        return LocalRequirePathFailure.new(LocalRequireResolution::Missing) unless File.realpath(path) == path
      rescue ex : File::NotFoundError
        return LocalRequirePathFailure.new(LocalRequireResolution::Missing)
      rescue ex : File::Error | IO::Error
        return LocalRequirePathFailure.new(LocalRequireResolution::CaptureFailure)
      end

      LocalRequireTarget.new(path)
    end

    private def within_root?(path : Path) : Bool
      root_parts = Path.new(@context.canonical_project_root).parts
      path_parts = path.parts
      return false if path_parts.size < root_parts.size
      root_parts.each_with_index.all? { |part, index| path_parts[index] == part }
    end
  end
end
