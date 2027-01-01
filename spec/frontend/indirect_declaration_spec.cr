require "../spec_helper"

# Declarations below a control, exception or call-block body. A form that the
# tree cannot own must come back as Unsupported from the parser itself; before
# this rule the final ownership validators raised for it.
private INDIRECT_DECLARATION_PROFILES = {
  AdamasV2::SourceLanguageProfile::Crystal,
  AdamasV2::SourceLanguageProfile::ExperimentalAdamas,
}

# Every body that keeps the root statement context, with `%` for its statement.
private INDIRECT_DECLARATION_BODIES = {
  "if"          => "if ready\n  %\nend\n",
  "else"        => "if ready\n  1\nelse\n  %\nend\n",
  "elsif"       => "if ready\n  1\nelsif other\n  %\nend\n",
  "unless"      => "unless ready\n  %\nend\n",
  "unless else" => "unless ready\n  1\nelse\n  %\nend\n",
  "begin"       => "begin\n  %\nend\n",
  "last begin"  => "begin\n  1\n  %\nend\n",
  "rescue"      => "begin\n  1\nrescue\n  %\nend\n",
  "ensure"      => "begin\n  1\nensure\n  %\nend\n",
  "do block"    => "consume do\n  %\nend\n",
  "nested if"   => "if ready\n  if other\n    %\n  end\nend\n",
  "block if"    => "consume do\n  if ready\n    %\n  end\nend\n",
}

private INDIRECT_DECLARATION_CASE_BODIES = {
  "when"      => "case ready\nwhen 1\n  %\nend\n",
  "case else" => "case ready\nwhen 1\n  1\nelse\n  %\nend\n",
}

private def indirect_declaration_parse(source : String, profile) : AdamasV2::ParseResult
  revision = AdamasV2::SourceRevision.capture(
    AdamasV2::SourceUnitKey.new("indirect-declaration", "mem://indirect-declaration", "root"), source.to_slice
  )
  AdamasV2::Parser.new(revision, language_profile: profile).parse
end

private def indirect_declaration_refused(source : String, message : String, label : String)
  INDIRECT_DECLARATION_PROFILES.each do |profile|
    result = indirect_declaration_parse(source, profile)
    result.status.should eq(AdamasV2::ParseStatus::Unsupported), "#{profile} #{label}: #{result.issue.try(&.message)}"
    result.issue.not_nil!.message.should eq(message), "#{profile} #{label}"
    result.tree.should be_nil
  end
end

private def indirect_declaration_accepted(source : String, label : String, &)
  INDIRECT_DECLARATION_PROFILES.each do |profile|
    result = indirect_declaration_parse(source, profile)
    result.status.should eq(AdamasV2::ParseStatus::Complete), "#{profile} #{label}: #{result.issue.try(&.message)}"
    yield result.tree.not_nil! if result.status.complete?
  end
end

describe "declarations below root control bodies" do
  it "refuses callable definitions there without failing in a validator" do
    definitions = {
      "typed"     => "def value : Int32\n  1\nend",
      "plain"     => "def value\n  1\nend",
      "private"   => "private def value\n  1\nend",
      "protected" => "protected def value\n  1\nend",
    }
    INDIRECT_DECLARATION_BODIES.each do |owner, body|
      definitions.each do |name, definition|
        message = if !owner.includes?("block")
                    "definitions inside root control bodies are outside the parser slice"
                  elsif definition.starts_with?("def")
                    "nested function definition is outside the parser slice"
                  else
                    "visible method wrappers are supported only at the root or in nominal bodies"
                  end
        indirect_declaration_refused(body.sub("%", definition), message, "#{name} in #{owner}")
      end
    end
  end

  it "refuses type aliases there as it does in other indirect owners" do
    INDIRECT_DECLARATION_BODIES.each do |owner, body|
      indirect_declaration_refused(body.sub("%", "alias Count = Int32"),
        "root type aliases are supported only as direct source declarations", "alias in #{owner}")
    end
  end

  it "keeps the same definitions in the bodies that own them" do
    {
      "root"         => "1\ndef value\n  1\nend\n2\n",
      "root private" => "1\nprivate def value\n  1\nend\n2\n",
      "module"       => "module Outer\n  def self.value\n    1\n  end\nend\n",
      "class"        => "class Outer\n  private def value\n    1\n  end\nend\n",
    }.each do |label, source|
      indirect_declaration_accepted(source, label, &.nodes.count(&.kind.method_def?).should(eq(1)))
    end
    indirect_declaration_accepted("alias Count = Int32\n", "root alias", &.nodes.count(&.kind.type_alias?).should(eq(1)))
  end

  it "refuses declarations that a Case arm cannot own" do
    declarations = {
      "class Inner\nend", "struct Inner\nend", "module Inner\nend", "enum Inner\n  Ready\nend",
      "lib Inner\n  fun ping\nend", "macro inner\n  1\nend", "private class Inner\nend",
    }
    INDIRECT_DECLARATION_CASE_BODIES.each do |owner, body|
      declarations.each do |declaration|
        indirect_declaration_refused(body.sub("%", declaration),
          "this statement is outside Case arm statement slots", "#{declaration.lines.first} in #{owner}")
      end
      indirect_declaration_accepted(body.sub("%", "count = 1\n  count += 1"), owner) { }
    end
  end

  it "reads libraries and annotations in every branch and exception body" do
    libraries = {
      "fun"        => "lib Inner\n  fun ping\nend",
      "aggregates" => "lib Inner\n  struct Pair\n    left : Int32\n  end\n  union Word\n    bits : Int32\n  end\n  enum State\n    Ready\n  end\n  fun ping\nend",
    }
    INDIRECT_DECLARATION_BODIES.each do |owner, body|
      libraries.each do |name, library|
        indirect_declaration_accepted(body.sub("%", library), "#{name} library in #{owner}", &.nodes.count(&.kind.lib_def?).should(eq(1)))
      end
      indirect_declaration_accepted(body.sub("%", "annotation Inner\nend"), "annotation in #{owner}", &.nodes.count(&.kind.annotation_def?).should(eq(1)))
    end
    # The names after `else` and `elsif` still belong to the outer chain.
    chain = "if ready\n  lib A\n    union Word\n      bits : Int32\n    end\n  end\nelsif other\n  private annotation B\n  end\nelse\n  3\nend\n"
    indirect_declaration_accepted(chain, "chain") do |tree|
      tree.nodes.count(&.kind.if?).should eq(2)
      tree.nodes.count(&.kind.lib_def?).should eq(1)
    end
  end

  it "keeps lib, union and annotation as ordinary names" do
    source = "union = 1\nif ready\n  union\nelsif other\n  record.lib\nelse\n  consume(annotation: union)\nend\n"
    indirect_declaration_accepted(source, "names", &.nodes.count(&.kind.lib_def?).should(eq(0)))
  end

  it "does not read foreign field names as locals of an enclosing body" do
    {"struct", "union"}.each do |kind|
      {"module", "class"}.each do |owner|
        source = "#{owner} Outer\n  lib Inner\n    #{kind} Pair\n      left, right : Int32\n    end\n  end\nend\n"
        indirect_declaration_accepted(source, "#{kind} in #{owner}", &.nodes.count(&.kind.lib_aggregate_field?).should(eq(1)))
      end
    end
  end
end

describe "line continuations in definition headers" do
  it "refuses a backslash before a line break inside a header" do
    definition = "line continuations inside a definition header are outside the parser slice"
    foreign = "line continuations inside an FFI function header are outside the parser slice"
    {
      {"def \\\n  value\n  1\nend\n", definition},
      {"def \\\n  value(count : Int32) : Int32\n  count\nend\n", definition},
      {"class Outer\n  private def \\\n    value(count : Int32) : Int32\n    count\n  end\nend\n", definition},
      {"private def \\\n  value\n  1\nend\n", definition},
      {"class Outer\n  def \\\n    value=(count)\n    1\n  end\nend\n", definition},
      {"abstract class Outer\n  abstract def \\\n    value\nend\n", definition},
      {"lib Inner\n  fun \\\n    ping\nend\n", foreign},
      {"lib Inner\n  fun ping(\\\n    count : Int32)\nend\n", foreign},
    }.each { |(source, message)| indirect_declaration_refused(source, message, source.inspect) }
  end

  it "keeps line breaks and comments that a header already allowed" do
    {
      "def\n  value\n  1\nend\n",
      "def value(\n  count : Int32,\n  limit : Int32\n) : Int32\n  count\nend\n",
      "class Outer\n  private def # name\n    value\n    1\n  end\nend\n",
    }.each { |source| indirect_declaration_accepted(source, source.inspect, &.nodes.count { |node| node.kind.method_def? || node.kind.function_def? }.should(eq(1))) }
  end

  it "refuses a visible receiver method that breaks the line before self" do
    message = "a visible receiver method requires 'self' on the line of its 'def'"
    {"private def\n    self.value", "protected def # name\n    self.value", "private def\n\n    self.value"}.each do |header|
      indirect_declaration_refused("class Outer\n  #{header}\n    1\n  end\nend\n", message, header.inspect)
    end
    {"private def self.value", "private def\tself.value", "def\n    self.value"}.each do |header|
      indirect_declaration_accepted("class Outer\n  #{header}\n    1\n  end\nend\n", header.inspect, &.nodes.count(&.kind.method_def?).should(eq(1)))
    end
  end
end

describe "multiline signatures without a nominal owner" do
  it "reads a visible root method with ordinary parameters" do
    parameters = {
      "\n  left : Int32,\n  right : Int32,\n", "left : Int32,\n  right : Int32", "\n  *left : Int32\n", "left : Array(\n  Int32)",
    }
    {"private", "protected"}.each do |visibility|
      parameters.each do |list|
        definition = "#{visibility} def value(#{list}) : Int32\n  1\nend\n"
        {definition, "1\n#{definition}2\n"}.each do |source|
          indirect_declaration_accepted(source, source.inspect) do |tree|
            tree.nodes.count(&.kind.method_def?).should eq(1)
            tree.nodes.count(&.kind.visibility_modifier?).should eq(1)
          end
        end
      end
    end
  end

  it "refuses a default on a later line at the root with or without a modifier" do
    {"def", "private def", "protected def"}.each do |keyword|
      definition = "#{keyword} value(\n  count : Int32 = 1\n) : Int32\n  1\nend\n"
      {definition, "1\n#{definition}2\n"}.each do |source|
        indirect_declaration_refused(source, "multiline root def signatures with defaults are outside the parser slice", source.inspect)
      end
      indirect_declaration_accepted("#{keyword} value(count : Int32 = 1) : Int32\n  1\nend\n", keyword) { }
      indirect_declaration_accepted("class Outer\n  #{definition}end\n", "#{keyword} in a class") { }
    end
  end

  it "refuses parameters that an abstract method cannot own" do
    {
      "&block : Int32 -> Int32"         => "block parameters in abstract methods are outside the parser slice",
      "count : Int32, *, limit : Int32" => "keyword-only separators in abstract methods are outside the parser slice",
      "\n    count : Int32 = 1\n  "     => "multiline abstract method signatures with defaults are outside the parser slice",
      "\n    @count : Int32\n  "        => "multiline abstract method signatures with defaults are outside the parser slice",
    }.each do |parameters, message|
      {"abstract def", "private abstract def"}.each do |keyword|
        indirect_declaration_refused("abstract class Outer\n  #{keyword} value(#{parameters}) : Int32\nend\n", message, "#{keyword} #{parameters.inspect}")
      end
    end
    {"count : Int32 = 1", "\n    count : Int32,\n    limit : Int32\n  ", "*counts : Int32"}.each do |parameters|
      indirect_declaration_accepted("abstract class Outer\n  abstract def value(#{parameters}) : Int32\nend\n", parameters.inspect,
        &.nodes.count(&.kind.abstract_method_def?).should(eq(1)))
    end
  end
end
