require "../support/hosted_cleanup"
require "../support/module_awaits"

private alias AwaitClients = AdamasV2::SpecSupport::ModuleAwaits

describe "cross-module await elision runtime behavior" do
  {"debug", "release"}.each do |mode|
    {"serial"           => "private names, checked arithmetic and unused arguments",
     "mixed"            => "a saved handle and an inlined worker with the same private name",
     "serial_records"   => "private struct layouts and checked getters",
     "parallel_records" => "FIFO and cancellation across two record completions",
     "parallel_await"   => "FIFO event order and cancellation",
     "typed_elision"    => "typed propagation, matching and sibling delivery"}.each do |name, behavior|
      it "preserves #{behavior} through imported awaits in #{mode}" do
        fixture, files = case name
                         when "serial_records"   then {"module_await/combined", AwaitClients.serial_records}
                         when "parallel_records" then {"parallel_await", AwaitClients.parallel_records}
                         when "serial", "mixed"
                           units = AwaitClients.serial
                           if name == "mixed"
                             units["right.adm"] = units["right.adm"].sub("await leaf(n)", "saved = leaf(n)\n    await saved")
                           end
                           {"module_await/combined", units}
                         else
                           {name, AwaitClients.split(name)}
                         end
        root = files.delete("main.adm").not_nil!
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root,
          File.read(File.join(AwaitClients::FIXTURES, "#{fixture}.c")),
          modules: files, scheduler_selectors: [] of Int32, replay: true, compare_native: true,
          interposer: File.join(AwaitClients::FIXTURES, "heap_observe.c"))
      end
    end
    it "keeps one-word returns and shared record workers distinct in #{mode}" do
      { {AwaitClients.flag_result, 42, -1}, {AwaitClients.shared_record, 234, -99} }.each do |files, positive, negative|
        root = files.delete("main.adm").not_nil!
        client = <<-C
          #include "scalar_export.h"
          #include "replay_export.h"
          static int check(int n, int value) {
              struct total_result out = {0};
              struct total_replay_plan plan = {0};
              struct total_replay_result ref = {0};
              if (total(n, &out) != TOTAL_OK || out.value != value || out.detail || out.cleanup) return 1;
              if (total_replay(n, &plan, &ref) != TOTAL_REPLAY_OK) return 2;
              return ref.value != value || ref.detail || ref.cleanup;
          }
          int main(void) { return check(1, #{positive}) || check(-2, #{negative}); }
          C
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root, client,
          modules: files, scheduler_selectors: [] of Int32, replay: true, compare_native: true)
      end
    end
  end
end

describe "cross-module multiword record await runtime behavior" do
  {"debug", "release"}.each do |mode|
    it "preserves imported record fields, widened errors, FIFO and cancellation in native and replay #{mode}" do
      fixture = File.join(AwaitClients::FIXTURES, "module_record_await")
      modules = {} of String => String
      %w(types.adm leaf.adm worker.adm).each do |name|
        modules[name] = File.read(File.join(fixture, name))
      end

      AdamasV2::SpecSupport::HostedCleanup.check(mode, "c",
        File.read(File.join(fixture, "main.adm")),
        File.read(File.join(fixture, "combined.c")),
        modules: modules, scheduler_selectors: [] of Int32, replay: true,
        compare_native: true,
        interposer: File.join(AwaitClients::FIXTURES, "heap_observe.c"))
    end
  end
end
