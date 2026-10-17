require "../../spec_helper"
require "random/secure"
require "../../../src/adamas_v2"

private class NamedTypeArgumentHirWorkspace
  getter root : String
  @owned : Bool = false
  @created_files : Array(String) = [] of String

  def initialize
    @root = ""
    32.times do
      candidate = File.join(
        Dir.tempdir,
        "adamas-v2-named-type-hir-#{Process.pid}-#{Random::Secure.rand(UInt64)}"
      )
      begin
        Dir.mkdir(candidate, 0o700)
        @root = candidate
        @owned = true
        break
      rescue ex : File::AlreadyExistsError
        next
      end
    end
    raise IO::Error.new("could not create an exclusive named-type HIR fixture directory") unless @owned
  end

  def write(name : String, bytes : String) : Nil
    unless ["main.cr", "lib.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    unless @owned && !File.symlink?(@root) && Dir.exists?(@root)
      raise ArgumentError.new("named-type HIR fixture workspace is not owned")
    end
    @created_files << name unless @created_files.includes?(name)
    File.write(File.join(@root, name), bytes)
  end

  def path(name : String) : String
    unless ["main.cr", "lib.cr"].includes?(name)
      raise ArgumentError.new("fixture name is outside the owned workspace")
    end
    File.expand_path(name, @root)
  end

  def remove : Nil
    return unless @owned
    if File.symlink?(@root) || !Dir.exists?(@root)
      raise IO::Error.new("owned named-type HIR fixture directory changed identity")
    end
    @created_files.each do |name|
      path = File.join(@root, name)
      if File.symlink?(path) || File.file?(path)
        File.delete(path)
      elsif File.exists?(path)
        raise IO::Error.new("unexpected entry in owned named-type HIR fixture directory")
      end
    end
    Dir.delete(@root)
    @owned = false
  end
end

private class NamedTypeArgumentHirParserPort < AdamasV2::SingleUnitParserPort
  def parse(revision : AdamasV2::SourceRevision, budget : AdamasV2::ParseBudget) : AdamasV2::ParseResult
    AdamasV2::Parser.new(revision, budget).parse
  end
end

private def named_type_argument_hir_parse(
  workspace : NamedTypeArgumentHirWorkspace,
) : AdamasV2::ParsedSourceSnapshot
  provider = AdamasV2::FileSourceProvider.new(
    project_root: workspace.root,
    workspace_id: "named-type-argument-hir-workspace",
    resolution_root_id: "named-type-argument-hir-root"
  )
  budget = AdamasV2::CompileSessionBudget.new(
    max_units: 2,
    max_require_edges: 1,
    max_dependency_depth: 1,
    max_file_bytes: 16_384_i64,
    max_aggregate_bytes: 32_768_i64,
    parse_budget: AdamasV2::ParseBudget.new
  )
  AdamasV2::CompileSession.new(
    source_provider: provider,
    unit_parser: NamedTypeArgumentHirParserPort.new,
    budget: budget
  ).run(root_path: workspace.path("main.cr"))
end

private def named_type_argument_hir_source_text(
  revision : AdamasV2::SourceRevision,
  span : AdamasV2::SourceSpan,
) : String
  String.new(revision.bytes[span.start_byte.to_i...span.end_byte.to_i])
end

private def assert_named_type_hir_annotation(
  tree : AdamasV2::SyntaxTree,
  revision : AdamasV2::SourceRevision,
) : Nil
  matches = tree.nodes.select do |node|
    next false unless node.kind.generic_type? && node.child_count == 2
    base = tree.resolve(node.children.first)
    base.kind.path? && named_type_argument_hir_source_text(revision, base.span) == "NamedTuple"
  end
  matches.size.should eq(1)
  generic = matches.first
  named_type_argument_hir_source_text(revision, generic.span).should eq("NamedTuple(path: String)")

  parameters = tree.nodes.select(&.kind.method_parameter?)
  parameters.size.should eq(1)
  parameters.first.child_count.should eq(1)
  tree.resolve(parameters.first.children.first).ref.should eq(generic.ref)

  generic_children = generic.children
  generic_children.size.should eq(2)
  tree.resolve(generic_children.first).kind.path?.should be_true
  argument = tree.resolve(generic_children.last)
  argument.kind.named_type_argument?.should be_true
  argument.name.should eq("path")
  argument.name_span.should_not be_nil
  named_type_argument_hir_source_text(revision, argument.name_span.not_nil!).should eq("path")
  named_type_argument_hir_source_text(revision, argument.span).should eq("path: String")
  argument.child_count.should eq(1)
  value_type = tree.resolve(argument.children.first)
  value_type.kind.path?.should be_true
  named_type_argument_hir_source_text(revision, value_type.span).should eq("String")
end

describe "named generic type arguments at the HIR boundary" do
  it "preserves the parsed key and value before the existing parameter-arity refusal" do
    workspace = NamedTypeArgumentHirWorkspace.new
    begin
      workspace.write("main.cr", "require \"./lib\"\nNamedTypeHirProbe.answer()\n")
      workspace.write("lib.cr", <<-CR)
        class NamedTypeHirProbe
          def self.answer(value : NamedTuple(path: String)) : Int32
            42
          end
        end
        CR

      parsed = named_type_argument_hir_parse(workspace)
      parsed.readiness.should eq(AdamasV2::CompileReadiness::ReadyForSemanticPhase)
      parsed.sources.units.size.should eq(2)
      parsed.sources.local_requires.size.should eq(1)

      dependency = parsed.sources.units.values.find { |unit| unit.key.uri.ends_with?("/lib.cr") }.not_nil!
      parse = parsed.parses[dependency.key]
      parse.status.complete?.should be_true
      tree = parse.tree.not_nil!
      assert_named_type_hir_annotation(tree, parse.revision)

      result = AdamasV2::ProjectHirCallBindingIndex.build(
        parsed,
        AdamasV2::ProjectNominalIndexBudget.new(
          max_units: 2,
          max_nodes: 4_000_i64,
          max_require_edges: 1_i64,
          max_events: 4_000_i64,
          max_unit_depth: 1,
          max_ast_depth: 128,
          max_total_source_bytes: 32_768_i64
        )
      )
      result.should be_a(AdamasV2::ProjectHirRejected)
      rejection = result.as(AdamasV2::ProjectHirRejected)
      rejection.code.should eq("UnsupportedCrossUnitHirShape")
      rejection.message.should eq("method inventory requires one direct zero-argument self method")
    ensure
      workspace.remove
    end
  end
end
