require "compiler/requires"
require "../../src/adamas_v2/semantic/owner_context_profile"

# Run with the locked Crystal compiler, its own CRYSTAL_PATH and LLVM_CONFIG.
# Reconcile the output with ProjectSelectorPrelude before changing the lock.
name = "PinSelectorPlain"
source = Crystal::Compiler::Source.new("selector_profile.cr", "struct #{name}\nend")
compiler = Crystal::Compiler.new
compiler.no_codegen = true
compiler.no_cleanup = true
program = compiler.compile(source, "unused").program
roots = program.types.keys.reject { |root| root == name }.sort
expected_roots = AdamasV2::OwnerContextProfile.root_registrations.map(&.name).sort
raise "root registrations differ from the owner context profile" unless roots == expected_roots

pending = [program.types[name]] of Crystal::Type
visited = Set(Crystal::Type).new
names = Set(String).new
until pending.empty?
  type = pending.pop
  next unless visited.add?(type)
  raise "unexpected selector parent #{type}" unless type.is_a?(Crystal::NonGenericClassType)
  raise "instance macro on #{type}" unless type.macros.try(&.empty?) != false
  raise "instance hook on #{type}" unless type.hooks.try(&.empty?) != false
  metaclass = type.metaclass.as(Crystal::ModuleType)
  raise "metaclass hook on #{type}" unless metaclass.hooks.try(&.empty?) != false
  type.defs.try &.each_key { |method| names << method }
  pending.concat(type.parents)
end

raise "unexpected default struct hierarchy" unless visited.map(&.to_s).sort == ["Object", name, "Struct", "Value"]
raise "program hook in the default prelude" unless program.hooks.try(&.empty?) != false
program.macros.try &.each_key { |macro_name| names << macro_name }
puts names.to_a.sort
