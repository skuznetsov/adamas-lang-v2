require "spec"
require "compiler/crystal/syntax"

require "../../tools/oracle/pin_full_ast_projection/types"
require "../../tools/oracle/pin_full_ast_projection/locations"
require "../../tools/oracle/pin_full_ast_projection/values"
require "../../tools/oracle/pin_full_ast_projection/schema"
require "../../tools/oracle/pin_full_ast_projection/graph"

describe PinFullAstProjection do
  it "permits only the reciprocal Block.call identity backlink" do
    block = Crystal::Block.new([] of Crystal::Var, Crystal::Nop.new)
    call = Crystal::Call.new(nil, "with_block", block: block)

    block.call.not_nil!.object_id.should eq(call.object_id)
    PinFullAstProjection.project(call)["objects"].as_a.size.should eq(3)
  end

  it "rejects an Expressions self-cycle" do
    expressions = Crystal::Expressions.new
    expressions.expressions << expressions

    error = expect_raises(PinFullAstProjection::ProjectionUnsupported) do
      PinFullAstProjection.project(expressions)
    end
    error.message.not_nil!.should contain("cycle")
  end

  it "rejects a longer Block.body path back to its owning Call" do
    expressions = Crystal::Expressions.new
    block = Crystal::Block.new([] of Crystal::Var, Crystal::Nop.new)
    block.body = expressions
    call = Crystal::Call.new(nil, "with_block", block: block)
    expressions.expressions << call

    error = expect_raises(PinFullAstProjection::ProjectionUnsupported) do
      PinFullAstProjection.project(call)
    end
    error.message.not_nil!.should contain("cycle")
    error.message.not_nil!.should contain("4 internal edge occurrences")
  end

  it "rejects an extra Call.args path through an otherwise reciprocal Call/Block pair" do
    block = Crystal::Block.new([] of Crystal::Var, Crystal::Nop.new)
    call = Crystal::Call.new(nil, "with_block", block: block)
    call.args << block

    error = expect_raises(PinFullAstProjection::ProjectionUnsupported) do
      PinFullAstProjection.project(call)
    end
    error.message.not_nil!.should contain("cycle")
    error.message.not_nil!.should contain("3 internal edge occurrences")
  end

  it "permits nested reciprocal Call/Block pairs with an acyclic cross-edge" do
    inner_block = Crystal::Block.new([] of Crystal::Var, Crystal::Nop.new)
    inner_call = Crystal::Call.new(nil, "inner", block: inner_block)
    outer_block = Crystal::Block.new([] of Crystal::Var, inner_call)
    outer_call = Crystal::Call.new(nil, "outer", block: outer_block)

    projection = PinFullAstProjection.project(outer_call)
    projection["objects"].as_a.size.should eq(5)
  end

  it "permits an acyclic shared AST identity and emits it once" do
    shared = Crystal::Nop.new
    root = Crystal::Expressions.new([shared, shared] of Crystal::ASTNode)

    projection = PinFullAstProjection.project(root)
    objects = projection["objects"].as_a
    objects.size.should eq(2)
    expressions_field = objects[0].as_h["fields"].as_a.find do |field|
      field.as_h["name"].as_s == "expressions"
    end.not_nil!
    refs = expressions_field.as_h["value"].as_h["items"].as_a
    refs.size.should eq(2)
    refs[0].as_h["$ref"].should eq(refs[1].as_h["$ref"])
  end

  it "projects a 4,096-node acyclic reference graph" do
    root : Crystal::ASTNode = Crystal::Nop.new
    4_096.times do
      root = Crystal::Expressions.new([root] of Crystal::ASTNode)
    end

    PinFullAstProjection.project(root)["objects"].as_a.size.should eq(4_097)
  end
end
