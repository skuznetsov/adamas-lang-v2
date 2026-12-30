require "../support/hosted_cleanup"
require "../support/module_awaits"

private alias AwaitClients = AdamasV2::SpecSupport::ModuleAwaits

describe "cross-module await elision runtime behavior" do
  {"debug", "release"}.each do |mode|
    {"serial"         => "private names, checked arithmetic and unused arguments",
     "mixed"          => "a saved handle and an inlined worker with the same private name",
     "parallel_await" => "FIFO event order and cancellation",
     "typed_elision"  => "typed propagation, matching and sibling delivery"}.each do |name, behavior|
      it "preserves #{behavior} through imported awaits in #{mode}" do
        fixture = name.in?("serial", "mixed") ? "module_await/combined" : name
        files = fixture == name ? AwaitClients.split(name) : AwaitClients.serial
        if name == "mixed"
          files["right.adm"] = files["right.adm"].sub("await leaf(n)", "saved = leaf(n)\n    await saved")
        end
        root = files.delete("main.adm").not_nil!
        AdamasV2::SpecSupport::HostedCleanup.check(mode, "c", root,
          File.read(File.join(AwaitClients::FIXTURES, "#{fixture}.c")),
          modules: files, scheduler_selectors: [] of Int32, replay: true, compare_native: true,
          interposer: File.join(AwaitClients::FIXTURES, "heap_observe.c"))
      end
    end
  end
end
