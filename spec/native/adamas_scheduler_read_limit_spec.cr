require "../support/hosted_cleanup"

private SCHEDULER_READ_LIMIT_FIXTURES = File.join(__DIR__, "fixtures/hosted_scheduler")

describe "bounded task-local read buffers" do
  {"debug", "release"}.each do |mode|
    {"read_limit", "read_limit_tail", "read_limit_cancel"}.each do |fixture|
      it "runs #{fixture} with native and replay limits in #{mode}" do
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
          File.read(File.join(SCHEDULER_READ_LIMIT_FIXTURES, "#{fixture}.adm")),
          File.read(File.join(SCHEDULER_READ_LIMIT_FIXTURES, "#{fixture}.c")),
          scheduler_selectors: [] of Int32, replay: true, compare_native: true,
          interposer: File.join(SCHEDULER_READ_LIMIT_FIXTURES, "heap_observe.c"))
      end
    end
  end

  it "rejects a limit operand that transfers the receiver descriptor" do
    source = <<-ADM
      async def take_byte(feed : BorrowedInt32) : Int32 no alloc
        feed.await_bytes(1)
        2
      end
      fun moving_limit(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4).uninitialized
        scope do
          await feed.read_into(buffer, await take_byte(feed))
        end
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source,
      "a moved descriptor cannot be used again")
  end

  it "requires an Int32 bound" do
    source = <<-ADM
      fun bad_limit(feed : BorrowedInt32) : Int32 no alloc
        buffer = StaticArray(UInt8, 4).uninitialized
        await feed.read_into(buffer, true)
      end
      ADM
    AdamasV2::SpecSupport::HostedCleanup.refuse_descriptor(source, "expected Int32")
  end
end
