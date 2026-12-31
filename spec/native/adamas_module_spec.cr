require "../spec_helper"
require "../support/native_instance_bridge"
require "../support/toolchain_manifest"

# Corrupt only this spec's freshly lowered graph, after source resolution.
class AdamasV2::ScalarNode
  def redirect_module_call_for_spec(ref : AdamasV2::FunctionRef) : Nil
    @call_target = AdamasV2::ScalarCallTarget.new(ref)
  end
end

private def module_source_budget
  AdamasV2::ProjectNominalIndexBudget.new(
    max_units: 8, max_nodes: 4096_i64, max_require_edges: 16_i64, max_events: 4096_i64,
    max_unit_depth: 5, max_ast_depth: 128, max_total_source_bytes: 65_536_i64,
  )
end

private def with_adamas_modules(&)
  AdamasV2::SpecSupport::NativeInstanceBridge.with_scratch("adamas-modules") do |project|
    session = AdamasV2::CompileSession.new(
      source_provider: AdamasV2::FileSourceProvider.new(
        project_root: project, workspace_id: "modules", resolution_root_id: "project",
      ),
      unit_parser: AdamasV2::FrontendSingleUnitParserPort.new,
      budget: AdamasV2::CompileSessionBudget.new(
        max_units: 8, max_require_edges: 16, max_dependency_depth: 5,
        max_file_bytes: 65_536_i64, max_aggregate_bytes: 65_536_i64, parse_budget: AdamasV2::ParseBudget.new,
      ),
      experimental_adamas: true,
    )
    compiler = AdamasV2::NativeSliceCompiler.new(AdamasV2::SpecSupport.toolchain_manifest_path)
    yield project, session, compiler
  end
end

private def module_snapshot(project, session)
  snapshot = session.run(root_path: File.join(project, "main.adm"))
  snapshot.readiness.ready_for_semantic_phase?.should be_true, snapshot.diagnostics.first?.try(&.message)
  snapshot
end

private def execute_module_program(compiler, snapshot, output, mode)
  result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
  result.success?.should be_true, result.diagnostic.try(&.message)
  stdout = IO::Memory.new
  Process.run(result.executable_path.not_nil!, output: stdout).success?.should be_true
  stdout.to_s.should eq("VALUE 42\n")
end

private def check_module_object_guards(path, project, snapshot)
  revision = snapshot.sources.units[snapshot.sources.root].revision
  span = AdamasV2::SourceSpan.new(revision, 0_i64, 1_i64)
  original = File.read(path).to_slice
  section = ->(name : String) do
    (0..(original.size - 80)).find do |off|
      original[off, name.bytesize] == name.to_slice && original[off + 16, 7] == "__TEXT\0".to_slice
    end.not_nil!
  end
  word = ->(pos : Int32) { IO::ByteFormat::LittleEndian.decode(UInt32, original[pos, 4]).to_i }
  text = word.call(section.call("__text\0") + 48)
  frame = section.call("__eh_frame\0")
  word.call(frame + 60).should be >= 2
  fixups = word.call(frame + 56)
  mutant = File.join(project, "corrupt.o")
  proof = AdamasV2::SchedulerObjectProof
  bytes = original.dup
  bytes[fixups + 7] = 0x0e_u8 # UNSIGNED instead of SUBTRACTOR
  File.write(mutant, bytes)
  expect_raises(Exception, /invalid unwind relocation pair/) { proof.verify_scalar_module!(mutant, "adamas_hex_digit", span) }
  {0xd4001001_u32 => /exception instruction in text/, 0xd61f0000_u32 => /indirect branch in text/}.each do |insn, reason|
    bytes = original.dup
    IO::ByteFormat::LittleEndian.encode(insn, bytes[text, 4])
    File.write(mutant, bytes)
    expect_raises(Exception, reason) { proof.verify_scalar_module!(mutant, "adamas_hex_digit", span) }
  end
end

describe "explicit Adamas module visibility" do
  it "refuses a same-signature private target substituted between lowering and emission" do
    with_adamas_modules do |project, session, _|
      File.write(File.join(project, "main.adm"), <<-ADM
        import "./dep"
        def helper() : Int32
          0
        end
        compute()
        ADM
      )
      File.write(File.join(project, "dep.adm"), <<-ADM
        def helper() : Int32
          42
        end
        export def compute() : Int32 no alloc
          helper()
        end
        ADM
      )
      origins = AdamasV2::ProjectSourceOrigins.seal(module_snapshot(project, session), module_source_budget)
        .as(AdamasV2::ProjectSourceOriginsSealed).origins
      inventory = AdamasV2::ProjectFunctionInventory.build(origins)
      program = AdamasV2::ProjectScalarProgramLowerer.new(origins, inventory, origins.root_origin).lower.program.not_nil!
      AdamasV2::ProjectScalarEmissionPlan.build(program)
      compute = inventory.candidates.find { |candidate| candidate.name == "compute" }.not_nil!
      other = inventory.candidates.find { |candidate| candidate.origin.same?(origins.root_origin) }.not_nil!
      call = program.resolve(compute.reference).tree.nodes.find(&.kind.function_call?).not_nil!
      call.redirect_module_call_for_spec(other.reference)
      expect_raises(ArgumentError, /caller-bound/) { AdamasV2::ProjectScalarEmissionPlan.build(program) }
    end
  end

  it "prevents legacy HIR batch lookup from exposing a private dependency" do
    with_adamas_modules do |project, session, _|
      File.write(File.join(project, "main.adm"), "import \"./dep\"\nsecret()\n")
      File.write(File.join(project, "dep.adm"), "def secret() : Int32\n  42\nend\n")
      hir = AdamasV2::ProjectHirSourceSnapshot.capture(module_snapshot(project, session), module_source_budget)
        .as(AdamasV2::ProjectHirSourceSnapshot)
      index = AdamasV2::ProjectCallableIndex.from_snapshot(hir)
      site = index.inventory.call_sites.find { |call| call.name == "secret" }.not_nil!
      result = index.lookup_for_batch(site, [] of AdamasV2::ProjectCallableScalarType)
      result.should be_a(AdamasV2::ProjectCallableLookupUnknown)
      result.as(AdamasV2::ProjectCallableLookupUnknown).reason.unsupported_owner_profile?.should be_true
    end
  end

  it "does not silently lower imported projects as scheduled or fallible programs" do
    with_adamas_modules do |project, session, compiler|
      File.write(File.join(project, "dep.adm"), "export def value() : Int32\n  42\nend\n")
      {"async def work() : Int32\n  value()\nend", "def work() : Int32 fails Int32\n  fail => value()\nend"}.each do |decl|
        File.write(File.join(project, "main.adm"), "import \"./dep\"\n#{decl}\n0\n")
        output = File.join(project, "out")
        result = compiler.compile(module_snapshot(project, session), output, AdamasV2::PinnedCrystalProfileLock::TARGET)
        result.success?.should be_false, decl
        result.diagnostic.should_not be_nil
        File.exists?(output).should be_false
      end
    end
  end

  it "keeps private calls local and checks a changed transitive callee at its own source" do
    with_adamas_modules do |project, session, compiler|
      File.write(File.join(project, "main.adm"), <<-ADM
        import "./mid"
        def step(x : Int32) : Int32
          x + 1
        end
        def entry(x : Int32) : Int32 no alloc
          step(x) + compute(x)
        end
        entry(15)
        ADM
      )
      File.write(File.join(project, "mid.adm"), <<-ADM
        import "./leaf"
        export def compute(x : Int32) : Int32
          increment(x) + 1
        end
        ADM
      )
      leaf = File.join(project, "leaf.adm")
      good = <<-ADM
        def step(x : Int32) : Int32
          x + 10
        end
        export def increment(x : Int32) : Int32
          step(x)
        end
        ADM
      File.write(leaf, good)
      original = module_snapshot(project, session)
      File.write(leaf, good.sub("x + 10", "if false\n    Array(Int32).new\n    x\n  else\n    x + 10\n  end"))
      changed = module_snapshot(project, session)
      File.write(leaf, good.sub("export def", "def"))
      hidden = module_snapshot(project, session)
      {"debug", "release"}.each do |mode|
        execute_module_program(compiler, original, File.join(project, mode), mode)
        output = File.join(project, "bad-#{mode}")
        result = compiler.compile(changed, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
        diagnostic = result.diagnostic.not_nil!
        diagnostic.code.no_alloc_unproven?.should be_true, diagnostic.message
        diagnostic.message.should contain("entry -> compute -> increment -> step")
        span = diagnostic.range.as(AdamasV2::SourceSpan)
        revision = changed.sources.units.values.find { |unit| unit.canonical_absolute_path == leaf }.not_nil!.revision
        span.validate_for!(revision)
        String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i]).should eq("Array(Int32).new")
        File.exists?(output).should be_false
        result = compiler.compile(hidden, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode, harness: true)
        result.success?.should be_false
        result.diagnostic.not_nil!.message.should contain("increment")
        File.exists?(output).should be_false
      end
    end
  end

  it "does not leak functions through private, transitive, reverse or sibling calls, even in unused bodies" do
    with_adamas_modules do |project, session, compiler|
      root = File.join(project, "main.adm")
      dep = File.join(project, "dep.adm")
      imports = "import \"./dep\"\nimport \"./other\"\n"
      File.write(File.join(project, "other.adm"), "export def sibling() : Int32\n  1\nend\n")
      File.write(File.join(project, "leaf.adm"), "export def leaf() : Int32\n  42\nend\n")
      header = "import \"./leaf\"\ndef secret() : Int32\n  leaf()\nend\n"
      {"secret", "leaf", "parent", "sibling"}.each do |name|
        from_root = name.in?("secret", "leaf")
        File.write(root, imports + "def parent() : Int32\n  1\nend\n" + (from_root ? "#{name}()\n" : "0\n"))
        File.write(dep, header + "export def visible() : Int32\n  #{from_root ? "secret" : name}()\nend\n")
        output = File.join(project, name)
        result = compiler.compile(module_snapshot(project, session), output, AdamasV2::PinnedCrystalProfileLock::TARGET)
        result.success?.should be_false
        result.diagnostic.not_nil!.message.should contain("function '#{name}' is not visible")
        File.exists?(output).should be_false
      end
    end
  end

  it "rejects competing bindings, dependency initializers, C entries and unused private promises" do
    with_adamas_modules do |project, session, compiler|
      public_def = "export def value() : Int32\n  1\nend\n"
      File.write(File.join(project, "other.adm"), public_def)
      {
        {"import \"./other\"\n", public_def, "ambiguous module function 'value'"},
        {"def value() : Int32\n  2\nend\n", public_def, "ambiguous module function 'value'"},
        {"", public_def + "value()\n", "dependency units"},
        {"", "fun hidden() : Int32\n  1\nend\n", "only the root module"},
        {"", "def unsafe_helper() : Int32 no alloc\n  Array(Int32).new\n  0\nend\n", "cannot prove no alloc for unsafe_helper"},
      }.each do |root, dep, message|
        File.write(File.join(project, "main.adm"), "import \"./dep\"\n#{root}0\n")
        File.write(File.join(project, "dep.adm"), dep)
        output = File.join(project, "out")
        result = compiler.compile(module_snapshot(project, session), output, AdamasV2::PinnedCrystalProfileLock::TARGET)
        result.success?.should be_false, dep
        result.diagnostic.not_nil!.message.should contain(message)
        File.exists?(output).should be_false
      end
    end
  end

  it "executes a diamond with independent local declarations and a single shared leaf" do
    with_adamas_modules do |project, session, compiler|
      File.write(File.join(project, "main.adm"), "import \"./a\"\nimport \"./b\"\na() + b()\n")
      File.write(File.join(project, "leaf.adm"), "export def number() : Int32 no alloc\n  20\nend\n")
      {"a", "b"}.each_with_index do |name, i|
        File.write(File.join(project, "#{name}.adm"), <<-ADM
          import "./leaf"
          def extra() : Int32
            #{i * 2}
          end
          export def #{name}() : Int32
            number() + extra()
          end
          ADM
        )
      end
      snapshot = module_snapshot(project, session)
      snapshot.sources.units.size.should eq(4)
      execute_module_program(compiler, snapshot, File.join(project, "run"), "debug")
      File.write(File.join(project, "main.adm"), "import \"./b\"\nimport \"./a\"\na() + b()\n")
      execute_module_program(compiler, module_snapshot(project, session), File.join(project, "reverse"), "release")
      {"debug", "release"}.each do |mode|
        output = File.join(project, mode)
        result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
        result.success?.should be_true, result.diagnostic.try(&.message)
        Process.run(result.executable_path.not_nil!).success?.should be_true
        File.read(File.join(output, "module.ll")).should_not match(/@(malloc|calloc|realloc|GC_malloc|printf)\(/)
      end
    end
  end

  it "keeps the scalar C ABI for direct imports named like numeric conversions" do
    with_adamas_modules do |project, session, compiler|
      File.write(File.join(project, "main.adm"), <<-ADM
        import "./dep"
        fun score(n : Int32) : Int32 no alloc
          parse_float(format_into(format(parse_int(n)), 1))
        end
        ADM
      )
      File.write(File.join(project, "dep.adm"), <<-ADM
        export def parse_int(n : Int32) : Int32 no alloc
          n + 1
        end
        export def parse_float(n : Int32) : Int32 no alloc
          n - 1
        end
        export def format(n : Int32) : Int32 no alloc
          n + 1
        end
        export def format_into(n : Int32, k : Int32) : Int32 no alloc
          n + k
        end
        ADM
      )
      result = compiler.compile(module_snapshot(project, session), File.join(project, "out"),
        AdamasV2::PinnedCrystalProfileLock::TARGET, "release")
      result.success?.should be_true, result.diagnostic.try(&.message)
      File.read(result.export_paths.not_nil![:header_path]).should contain("int32_t score(int32_t);")
    end
  end

  it "links only the root C entry and compares the imported lexer predicate on every byte" do
    with_adamas_modules do |project, session, compiler|
      fixtures = File.join(__DIR__, "fixtures", "adamas_modules")
      {"main.adm", "digits.adm"}.each { |file| File.copy(File.join(fixtures, file), File.join(project, file)) }
      snapshot = module_snapshot(project, session)
      manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
      clang = manifest["tools"]["clang"]["path"].as_s
      args = manifest["link_arguments"].as_a.map(&.as_s.sub(/\A-fuse-ld=/, "--ld-path="))
      {"debug", "release"}.each do |mode|
        output = File.join(project, mode)
        result = compiler.compile(snapshot, output, AdamasV2::PinnedCrystalProfileLock::TARGET, mode)
        result.success?.should be_true, result.diagnostic.try(&.message)
        paths = result.export_paths.not_nil!
        check_module_object_guards(paths[:object_path], project, snapshot) if mode == "debug"
        header = File.read(paths[:header_path])
        header.should contain("adamas_hex_digit")
        header.should_not contain("hexadecimal_digit")
        header.should_not contain("decimal_digit")
        check = File.join(project, "check-#{mode}")
        log = IO::Memory.new
        flags = ["-std=c11", "-Wall", "-Wextra", "-Werror", "-I", output, File.join(fixtures, "check.c"), paths[:object_path], "-o", check]
        Process.run(clang, args + flags, output: log, error: log).success?.should be_true, log.to_s
        Process.run(check).success?.should be_true
      end
    end
  end

  it "blocks publication if code generation introduces a call outside the proved graph" do
    with_adamas_modules do |project, session, _|
      fixtures = File.join(__DIR__, "fixtures", "adamas_modules")
      {"main.adm", "digits.adm"}.each { |file| File.copy(File.join(fixtures, file), File.join(project, file)) }
      manifest = JSON.parse(File.read(AdamasV2::SpecSupport.toolchain_manifest_path))
      clang = manifest["tools"]["clang"]["path"].as_s
      source = File.join(project, "extra.c")
      File.write(source, "extern int extra(int); int adamas_hex_digit(int x) { return extra(x); }\n")
      wrapper = File.join(project, "llc")
      flags = ["-target", manifest["target"].as_s, "-O1", "-c", source, "-o", "#{wrapper}.o"]
      Process.run(clang, flags).success?.should be_true
      File.write(wrapper, <<-'SH')
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          exec "$0.real" "$@"
        fi
        for arg do
          output=$arg
        done
        exec /bin/cp "$0.o" "$output"
        SH
      File.chmod(wrapper, 0o700)
      tool = manifest["tools"]["llc"].as_h
      File.symlink(tool["path"].as_s, "#{wrapper}.real")
      tool["path"] = JSON::Any.new(wrapper)
      tool["sha256"] = JSON::Any.new(Digest::SHA256.hexdigest(File.read(wrapper)))
      path = File.join(project, "tools/native/toolchain-manifest.json")
      FileUtils.mkdir_p(File.dirname(path))
      FileUtils.mkdir_p(File.join(project, "tools/oracle"))
      oracle = "tools/oracle/oracle-manifest.json"
      File.copy(File.expand_path("../../#{oracle}", __DIR__), File.join(project, oracle))
      File.write(path, manifest.to_json)
      compiler = AdamasV2::NativeSliceCompiler.new(path)
      output = File.join(project, "out")
      result = compiler.compile(module_snapshot(project, session), output, AdamasV2::PinnedCrystalProfileLock::TARGET)
      diagnostic = result.diagnostic.not_nil!
      diagnostic.code.no_alloc_unproven?.should be_true, diagnostic.message
      diagnostic.message.should contain("unproved import _extra")
      result.export_paths.should be_nil
      File.exists?(output).should be_false
    end
  end
end
