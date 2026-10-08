require "c/fcntl"
require "c/unistd"

@[Link("c")]
lib CandidateTreeOS
  fun dup(fd : Int32) : Int32
  fun openat(dirfd : Int32, path : UInt8*, flags : Int32, ...) : Int32
  fun unlinkat(dirfd : Int32, path : UInt8*, flags : Int32) : Int32
  fun linkat(old_dirfd : Int32, old_path : UInt8*, new_dirfd : Int32, new_path : UInt8*, flags : Int32) : Int32
end

module CandidateSourceClosureTree
  class InputError < Exception
  end

  class OutputError < Exception
  end

  module SecureIO
    extend self

    private def canonical_components(path : String, label : String) : Array(String)
      if !path.starts_with?('/') || path.includes?('\0') || !path.valid_encoding?
        raise InputError.new("#{label} path must be absolute UTF-8 without NUL")
      end
      return [] of String if path == "/"
      if path.ends_with?('/')
        raise InputError.new("#{label} path is not canonical")
      end

      body = path.byte_slice(1, path.bytesize - 1)
      parts = body.split('/')
      if parts.empty? || parts.join("/") != body || parts.any? { |part| part.empty? || part == "." || part == ".." }
        raise InputError.new("#{label} path has a noncanonical component")
      end
      parts
    end

    private def open_directory_child(parent_fd : Int32, name : String, label : String) : Int32
      flags = LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC
      fd = CandidateTreeOS.openat(parent_fd, name.to_unsafe, flags, 0_i32)
      raise InputError.new("cannot open #{label} without following links") if fd < 0

      stat = uninitialized LibC::Stat
      if LibC.fstat(fd, pointerof(stat)) != 0 || (stat.st_mode & LibC::S_IFMT) != LibC::S_IFDIR
        LibC.close(fd)
        raise InputError.new("#{label} is not a directory")
      end
      fd
    end

    def open_absolute_directory(path : String, label : String) : Int32
      parts = canonical_components(path, label)
      flags = LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC
      current = LibC.open("/", flags, 0)
      raise InputError.new("cannot open filesystem root for #{label}") if current < 0

      begin
        parts.each do |part|
          child = open_directory_child(current, part, label)
          LibC.close(current)
          current = child
        end
        current
      rescue ex
        LibC.close(current) if current >= 0
        raise ex
      end
    end

    private def safe_relative_components(path : String, label : String) : Array(String)
      if path.empty? || path.starts_with?('/') || path.includes?('\\') || path.includes?('\0') || !path.valid_encoding?
        raise InputError.new("#{label} is not a canonical relative path")
      end
      parts = path.split('/')
      if parts.empty? || parts.join("/") != path || parts.any? { |part| part.empty? || part == "." || part == ".." }
        raise InputError.new("#{label} has a noncanonical path component")
      end
      parts
    end

    private def same_stamp?(before : LibC::Stat, after : LibC::Stat) : Bool
      before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_size == after.st_size &&
        before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
        before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec &&
        before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec &&
        before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
    end

    private def same_open_file?(before : LibC::Stat, after : LibC::Stat) : Bool
      before.st_dev == after.st_dev && before.st_ino == after.st_ino &&
        (after.st_mode & LibC::S_IFMT) == LibC::S_IFREG
    end

    private def read_regular_at(parent_fd : Int32, name : String, cap : Int32, label : String) : Bytes
      raise InputError.new("#{label} cap is invalid") if cap < 0
      flags = LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC
      fd = CandidateTreeOS.openat(parent_fd, name.to_unsafe, flags, 0_i32)
      if fd < 0
        errno = Errno.value.value
        raise InputError.new("cannot open #{label} without following links (errno=#{errno})")
      end

      begin
        before = uninitialized LibC::Stat
        if LibC.fstat(fd, pointerof(before)) != 0 || (before.st_mode & LibC::S_IFMT) != LibC::S_IFREG
          raise InputError.new("#{label} is not a regular file")
        end
        if before.st_size < 0 || before.st_size > cap
          raise InputError.new("#{label} exceeds its #{cap} byte bound")
        end

        buffer = Bytes.new(cap + 1)
        total = 0
        while total < buffer.size
          count = LibC.read(fd, buffer.to_unsafe + total, (buffer.size - total).to_u64)
          raise InputError.new("bounded read failed for #{label}") if count < 0
          break if count == 0
          total += count.to_i32
        end
        raise InputError.new("#{label} exceeds its #{cap} byte bound") if total > cap

        after = uninitialized LibC::Stat
        if LibC.fstat(fd, pointerof(after)) != 0 || !same_stamp?(before, after) || total != before.st_size
          raise InputError.new("#{label} changed while being read")
        end
        buffer[0, total].dup
      ensure
        LibC.close(fd)
      end
    end

    def read_absolute_regular(path : String, cap : Int32, label : String) : Bytes
      components = canonical_components(path, label)
      raise InputError.new("#{label} path names a directory") if components.empty?
      leaf = components.pop
      current = LibC.open("/", LibC::O_RDONLY | LibC::O_NOFOLLOW | LibC::O_NONBLOCK | LibC::O_CLOEXEC, 0)
      raise InputError.new("cannot open filesystem root for #{label}") if current < 0
      begin
        components.each do |part|
          child = open_directory_child(current, part, label)
          LibC.close(current)
          current = child
        end
        read_regular_at(current, leaf, cap, label)
      ensure
        LibC.close(current) if current >= 0
      end
    end

    def read_member(root_fd : Int32, relative_path : String, cap : Int32) : Bytes
      parts = safe_relative_components(relative_path, "source member")
      raise InputError.new("source member must be a .cr file under src") unless parts.size >= 2 && parts.first == "src" && parts.last.ends_with?(".cr")

      current = CandidateTreeOS.dup(root_fd)
      raise InputError.new("cannot duplicate repository root descriptor") if current < 0
      begin
        parts[0...-1].each do |part|
          child = open_directory_child(current, part, relative_path)
          LibC.close(current)
          current = child
        end
        read_regular_at(current, parts.last, cap, relative_path)
      ensure
        LibC.close(current) if current >= 0
      end
    end

    def write_exclusive_at(directory_fd : Int32, name : String, bytes : Bytes, cap : Int32, label : String) : Nil
      if name.empty? || name.includes?('/') || name.includes?('\\') || name.includes?('\0') || name == "." || name == ".."
        raise OutputError.new("#{label} is not a safe single filename")
      end
      if bytes.size > cap
        raise OutputError.new("#{label} exceeds its #{cap} byte bound")
      end

      temporary = ".#{name}.tmp"
      flags = LibC::O_WRONLY | LibC::O_CREAT | LibC::O_EXCL | LibC::O_NOFOLLOW | LibC::O_CLOEXEC
      fd = CandidateTreeOS.openat(directory_fd, temporary.to_unsafe, flags, 0o600_i32)
      raise OutputError.new("#{label} temporary destination already exists or cannot be created exclusively") if fd < 0
      published = false
      linked = false
      begin
        before = uninitialized LibC::Stat
        if LibC.fstat(fd, pointerof(before)) != 0 || (before.st_mode & LibC::S_IFMT) != LibC::S_IFREG
          raise OutputError.new("created #{label} is not a regular file")
        end
        offset = 0
        while offset < bytes.size
          count = LibC.write(fd, bytes.to_unsafe + offset, (bytes.size - offset).to_u64)
          raise OutputError.new("write failed for #{label}") if count <= 0
          offset += count.to_i32
        end
        raise OutputError.new("fsync failed for #{label}") if LibC.fsync(fd) != 0
        after = uninitialized LibC::Stat
        if LibC.fstat(fd, pointerof(after)) != 0 || !same_open_file?(before, after) || after.st_size != bytes.size
          raise OutputError.new("created #{label} changed while being published")
        end

        # A hard link publishes the complete inode atomically and fails if the
        # final name already exists. The temporary name remains private until
        # the file is fully written, fsynced, and size-checked.
        if CandidateTreeOS.linkat(directory_fd, temporary.to_unsafe, directory_fd, name.to_unsafe, 0) != 0
          raise OutputError.new("#{label} destination already exists or cannot be linked exclusively")
        end
        linked = true
        if CandidateTreeOS.unlinkat(directory_fd, temporary.to_unsafe, 0) != 0
          raise OutputError.new("could not remove temporary name for #{label}")
        end
        raise OutputError.new("directory fsync failed after #{label}") if LibC.fsync(directory_fd) != 0
        published = true
      ensure
        LibC.close(fd)
        unless published
          CandidateTreeOS.unlinkat(directory_fd, name.to_unsafe, 0) if linked
          CandidateTreeOS.unlinkat(directory_fd, temporary.to_unsafe, 0)
        end
      end
    end
  end
end
