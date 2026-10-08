require "spec"
require "c/sys/stat"
require "file_utils"
require "file/tempfile"
require "../../tools/candidate/source_closure_candidate_tree/secure_io"

private def candidate_tree_io_temporary_directory : String
  File.tempname(prefix: "candidate-tree-io", suffix: nil)
end

describe "candidate source-closure artifact I/O" do
  it "reads a bounded source member without consuming the caller's root descriptor" do
    root = candidate_tree_io_temporary_directory
    member_directory = File.join(root, "src/adamas_v2/frontend")
    FileUtils.mkdir_p(member_directory)
    member_path = File.join(member_directory, "raw_byte_range.cr")
    File.write(member_path, "module Sample\nend\n")
    root_fd : Int32? = nil

    begin
      root_fd = CandidateSourceClosureTree::SecureIO.open_absolute_directory(root, "test repository")
      relative_path = "src/adamas_v2/frontend/raw_byte_range.cr"
      expected = "module Sample\nend\n".to_slice

      CandidateSourceClosureTree::SecureIO.read_member(root_fd.not_nil!, relative_path, 64).should eq(expected)
      CandidateSourceClosureTree::SecureIO.read_member(root_fd.not_nil!, relative_path, 64).should eq(expected)

      root_stat_before = uninitialized LibC::Stat
      LibC.fstat(root_fd.not_nil!, pointerof(root_stat_before)).should eq(0)
      (root_stat_before.st_mode & LibC::S_IFMT).should eq(LibC::S_IFDIR)

      expect_raises(CandidateSourceClosureTree::InputError) do
        CandidateSourceClosureTree::SecureIO.read_member(root_fd.not_nil!, relative_path, 4)
      end

      alias_directory = File.join(root, "src/adamas_v2/linked")
      File.symlink("frontend", alias_directory)
      expect_raises(CandidateSourceClosureTree::InputError) do
        CandidateSourceClosureTree::SecureIO.read_member(
          root_fd.not_nil!, "src/adamas_v2/linked/raw_byte_range.cr", 64
        )
      end

      linked_member = File.join(member_directory, "linked.cr")
      File.symlink("raw_byte_range.cr", linked_member)
      expect_raises(CandidateSourceClosureTree::InputError) do
        CandidateSourceClosureTree::SecureIO.read_member(
          root_fd.not_nil!, "src/adamas_v2/frontend/linked.cr", 64
        )
      end

      root_stat_after = uninitialized LibC::Stat
      LibC.fstat(root_fd.not_nil!, pointerof(root_stat_after)).should eq(0)
      root_stat_after.st_dev.should eq(root_stat_before.st_dev)
      root_stat_after.st_ino.should eq(root_stat_before.st_ino)
      CandidateSourceClosureTree::SecureIO.read_member(root_fd.not_nil!, relative_path, 64).should eq(expected)
    ensure
      LibC.close(root_fd.not_nil!) if root_fd
      FileUtils.rm_rf(root)
    end
  end

  it "publishes exact nonempty bytes once and preserves them on destination refusal" do
    root = candidate_tree_io_temporary_directory
    Dir.mkdir(root)
    directory_fd : Int32? = nil

    begin
      directory_fd = CandidateSourceClosureTree::SecureIO.open_absolute_directory(root, "test output")
      original = Bytes[0x00_u8, 0x41_u8, 0x0a_u8, 0xff_u8]
      replacement = Bytes[0x42_u8, 0x00_u8]
      name = "member-000000.json"

      # A nonempty write changes the fresh file's size and timestamps. This
      # guards the prior bug where requiring the pre-write and post-write full
      # stat stamps to match rejected every successful publication.
      previous_umask = LibC.umask(0o077)
      begin
        CandidateSourceClosureTree::SecureIO.write_exclusive_at(
          directory_fd.not_nil!, name, original, 1024, "test artifact"
        )
      ensure
        LibC.umask(previous_umask)
      end
      published_path = File.join(root, name)
      File.exists?(published_path).should be_true
      published_info = File.info(published_path)
      published_info.type.should eq(File::Type::File)
      published_info.permissions.to_i.should eq(0o600)
      published_stat = uninitialized LibC::Stat
      LibC.stat(published_path.to_unsafe, pointerof(published_stat)).should eq(0)
      published_stat.st_uid.should eq(LibC.getuid)
      File.read(published_path).to_slice.should eq(original)
      CandidateSourceClosureTree::SecureIO.read_absolute_regular(published_path, 1024, "test artifact").should eq(original)

      expect_raises(CandidateSourceClosureTree::OutputError) do
        CandidateSourceClosureTree::SecureIO.write_exclusive_at(
          directory_fd.not_nil!, name, replacement, 1024, "test artifact"
        )
      end

      CandidateSourceClosureTree::SecureIO.read_absolute_regular(published_path, 1024, "test artifact").should eq(original)
      Dir.glob(File.join(root, ".#{name}.tmp")).should be_empty
    ensure
      LibC.close(directory_fd.not_nil!) if directory_fd
      FileUtils.rm_rf(root)
    end
  end
end
