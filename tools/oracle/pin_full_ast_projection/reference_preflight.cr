module PinFullAstProjection
  # The reference-only dispatch below is derived from schema-v1.json research
  # map f5aa0227...; this runtime guard binds it to the compiled schema digest.
  REFERENCE_PREFLIGHT_SCHEMA_MAP_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"
  REFERENCE_PREFLIGHT_AST_TYPES = [
    "Crystal::Nop",
    "Crystal::Expressions",
    "Crystal::NilLiteral",
    "Crystal::BoolLiteral",
    "Crystal::NumberLiteral",
    "Crystal::CharLiteral",
    "Crystal::StringLiteral",
    "Crystal::StringInterpolation",
    "Crystal::SymbolLiteral",
    "Crystal::ArrayLiteral",
    "Crystal::HashLiteral",
    "Crystal::NamedTupleLiteral",
    "Crystal::RangeLiteral",
    "Crystal::RegexLiteral",
    "Crystal::TupleLiteral",
    "Crystal::Var",
    "Crystal::Block",
    "Crystal::Call",
    "Crystal::NamedArgument",
    "Crystal::If",
    "Crystal::Unless",
    "Crystal::Assign",
    "Crystal::OpAssign",
    "Crystal::MultiAssign",
    "Crystal::InstanceVar",
    "Crystal::ReadInstanceVar",
    "Crystal::ClassVar",
    "Crystal::Global",
    "Crystal::And",
    "Crystal::Or",
    "Crystal::Arg",
    "Crystal::ProcNotation",
    "Crystal::Def",
    "Crystal::Macro",
    "Crystal::Not",
    "Crystal::PointerOf",
    "Crystal::SizeOf",
    "Crystal::InstanceSizeOf",
    "Crystal::AlignOf",
    "Crystal::InstanceAlignOf",
    "Crystal::Out",
    "Crystal::OffsetOf",
    "Crystal::VisibilityModifier",
    "Crystal::IsA",
    "Crystal::RespondsTo",
    "Crystal::Require",
    "Crystal::When",
    "Crystal::Case",
    "Crystal::Select",
    "Crystal::ImplicitObj",
    "Crystal::Path",
    "Crystal::ClassDef",
    "Crystal::ModuleDef",
    "Crystal::AnnotationDef",
    "Crystal::While",
    "Crystal::Until",
    "Crystal::Generic",
    "Crystal::TypeDeclaration",
    "Crystal::UninitializedVar",
    "Crystal::Rescue",
    "Crystal::ExceptionHandler",
    "Crystal::ProcLiteral",
    "Crystal::ProcPointer",
    "Crystal::Union",
    "Crystal::Self",
    "Crystal::Return",
    "Crystal::Break",
    "Crystal::Next",
    "Crystal::Yield",
    "Crystal::Include",
    "Crystal::Extend",
    "Crystal::LibDef",
    "Crystal::FunDef",
    "Crystal::TypeDef",
    "Crystal::CStructOrUnionDef",
    "Crystal::EnumDef",
    "Crystal::ExternalVar",
    "Crystal::Alias",
    "Crystal::Metaclass",
    "Crystal::Cast",
    "Crystal::NilableCast",
    "Crystal::TypeOf",
    "Crystal::Annotation",
    "Crystal::MacroExpression",
    "Crystal::MacroLiteral",
    "Crystal::MacroVerbatim",
    "Crystal::MacroIf",
    "Crystal::MacroFor",
    "Crystal::MacroVar",
    "Crystal::Underscore",
    "Crystal::Splat",
    "Crystal::DoubleSplat",
    "Crystal::MagicConstant",
    "Crystal::Asm",
    "Crystal::AsmOperand",
  ] of String

  def self.project_ast_reference_fields(node : Crystal::ASTNode, context : ProjectionContext) : JsonArray
    unless REFERENCE_PREFLIGHT_AST_TYPES.includes?(node.class.name.to_s)
      raise ProjectionUnsupported.new("reference_preflight", "uncovered AST class #{node.class.name}")
    end

    unless SCHEMA_MAP_SHA256 == REFERENCE_PREFLIGHT_SCHEMA_MAP_SHA256
      raise ProjectionUnsupported.new("reference_preflight", "field map binding changed")
    end

    fields = JsonArray.new

    if node.class == Crystal::Expressions
      typed = node.as(Crystal::Expressions)
      fields << field("expressions", encode_value(typed.expressions, context, "Crystal::Expressions.expressions (getter expressions, declared Array(ASTNode), owner Expressions, source src/compiler/crystal/syntax/ast.cr:175)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::StringInterpolation
      typed = node.as(Crystal::StringInterpolation)
      fields << field("expressions", encode_value(typed.expressions, context, "Crystal::StringInterpolation.expressions (getter expressions, declared Array(ASTNode), owner StringInterpolation, source src/compiler/crystal/syntax/ast.cr:498)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::ArrayLiteral
      typed = node.as(Crystal::ArrayLiteral)
      fields << field("elements", encode_value(typed.elements, context, "Crystal::ArrayLiteral.elements (getter elements, declared Array(ASTNode), owner ArrayLiteral, source src/compiler/crystal/syntax/ast.cr:550)", "Array(ASTNode)"))
      fields << field("of", encode_value(typed.of, context, "Crystal::ArrayLiteral.of (getter of, declared ASTNode?, owner ArrayLiteral, source src/compiler/crystal/syntax/ast.cr:551)", "ASTNode?"))
      fields << field("name", encode_value(typed.name, context, "Crystal::ArrayLiteral.name (getter name, declared ASTNode?, owner ArrayLiteral, source src/compiler/crystal/syntax/ast.cr:552)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::HashLiteral
      typed = node.as(Crystal::HashLiteral)
      fields << field("entries", encode_value(typed.entries, context, "Crystal::HashLiteral.entries (getter entries, declared Array(Entry), owner HashLiteral, source src/compiler/crystal/syntax/ast.cr:590)", "Array(Entry)"))
      fields << field("of", encode_value(typed.of, context, "Crystal::HashLiteral.of (getter of, declared Entry?, owner HashLiteral, source src/compiler/crystal/syntax/ast.cr:591)", "Entry?"))
      fields << field("name", encode_value(typed.name, context, "Crystal::HashLiteral.name (getter name, declared ASTNode?, owner HashLiteral, source src/compiler/crystal/syntax/ast.cr:592)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::NamedTupleLiteral
      typed = node.as(Crystal::NamedTupleLiteral)
      fields << field("entries", encode_value(typed.entries, context, "Crystal::NamedTupleLiteral.entries (getter entries, declared Array(Entry), owner NamedTupleLiteral, source src/compiler/crystal/syntax/ast.cr:637)", "Array(Entry)"))
      return fields
    end

    if node.class == Crystal::RangeLiteral
      typed = node.as(Crystal::RangeLiteral)
      fields << field("from", encode_value(typed.from, context, "Crystal::RangeLiteral.from (getter from, declared ASTNode, owner RangeLiteral, source src/compiler/crystal/syntax/ast.cr:669)", "ASTNode"))
      fields << field("to", encode_value(typed.to, context, "Crystal::RangeLiteral.to (getter to, declared ASTNode, owner RangeLiteral, source src/compiler/crystal/syntax/ast.cr:670)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::RegexLiteral
      typed = node.as(Crystal::RegexLiteral)
      fields << field("value", encode_value(typed.value, context, "Crystal::RegexLiteral.value (getter value, declared ASTNode, owner RegexLiteral, source src/compiler/crystal/syntax/ast.cr:698)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::TupleLiteral
      typed = node.as(Crystal::TupleLiteral)
      fields << field("elements", encode_value(typed.elements, context, "Crystal::TupleLiteral.elements (getter elements, declared Array(ASTNode), owner TupleLiteral, source src/compiler/crystal/syntax/ast.cr:723)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::Block
      typed = node.as(Crystal::Block)
      fields << field("args", encode_value(typed.args, context, "Crystal::Block.args (getter args, declared Array(Var), owner Block, source src/compiler/crystal/syntax/ast.cr:795)", "Array(Var)"))
      fields << field("body", encode_value(typed.body, context, "Crystal::Block.body (getter body, declared ASTNode, owner Block, source src/compiler/crystal/syntax/ast.cr:796)", "ASTNode"))
      fields << field("call", encode_value(typed.call, context, "Crystal::Block.call (getter call, declared Call?, owner Block, source src/compiler/crystal/syntax/ast.cr:797)", "Call?"))
      fields << field("unpacks", encode_value(typed.unpacks, context, "Crystal::Block.unpacks (getter unpacks, declared Hash(Int32, Expressions)?, owner Block, source src/compiler/crystal/syntax/ast.cr:803)", "Hash(Int32, Expressions)?"))
      return fields
    end

    if node.class == Crystal::Call
      typed = node.as(Crystal::Call)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::Call.obj (getter obj, declared ASTNode?, owner Call, source src/compiler/crystal/syntax/ast.cr:850)", "ASTNode?"))
      fields << field("args", encode_value(typed.args, context, "Crystal::Call.args (getter args, declared Array(ASTNode), owner Call, source src/compiler/crystal/syntax/ast.cr:852)", "Array(ASTNode)"))
      fields << field("block", encode_value(typed.block, context, "Crystal::Call.block (getter block, declared Block?, owner Call, source src/compiler/crystal/syntax/ast.cr:853)", "Block?"))
      fields << field("block_arg", encode_value(typed.block_arg, context, "Crystal::Call.block_arg (getter block_arg, declared ASTNode?, owner Call, source src/compiler/crystal/syntax/ast.cr:854)", "ASTNode?"))
      fields << field("named_args", encode_value(typed.named_args, context, "Crystal::Call.named_args (getter named_args, declared Array(NamedArgument)?, owner Call, source src/compiler/crystal/syntax/ast.cr:855)", "Array(NamedArgument)?"))
      return fields
    end

    if node.class == Crystal::NamedArgument
      typed = node.as(Crystal::NamedArgument)
      fields << field("value", encode_value(typed.value, context, "Crystal::NamedArgument.value (getter value, declared ASTNode, owner NamedArgument, source src/compiler/crystal/syntax/ast.cr:955)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::If
      typed = node.as(Crystal::If)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::If.cond (getter cond, declared ASTNode, owner If, source src/compiler/crystal/syntax/ast.cr:996)", "ASTNode"))
      fields << field("then", encode_value(typed.then, context, "Crystal::If.then (getter then, declared ASTNode, owner If, source src/compiler/crystal/syntax/ast.cr:997)", "ASTNode"))
      fields << field("else", encode_value(typed.else, context, "Crystal::If.else (getter else, declared ASTNode, owner If, source src/compiler/crystal/syntax/ast.cr:998)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Unless
      typed = node.as(Crystal::Unless)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::Unless.cond (getter cond, declared ASTNode, owner Unless, source src/compiler/crystal/syntax/ast.cr:1038)", "ASTNode"))
      fields << field("then", encode_value(typed.then, context, "Crystal::Unless.then (getter then, declared ASTNode, owner Unless, source src/compiler/crystal/syntax/ast.cr:1039)", "ASTNode"))
      fields << field("else", encode_value(typed.else, context, "Crystal::Unless.else (getter else, declared ASTNode, owner Unless, source src/compiler/crystal/syntax/ast.cr:1040)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Assign
      typed = node.as(Crystal::Assign)
      fields << field("target", encode_value(typed.target, context, "Crystal::Assign.target (getter target, declared ASTNode, owner Assign, source src/compiler/crystal/syntax/ast.cr:1082)", "ASTNode"))
      fields << field("value", encode_value(typed.value, context, "Crystal::Assign.value (getter value, declared ASTNode, owner Assign, source src/compiler/crystal/syntax/ast.cr:1083)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::OpAssign
      typed = node.as(Crystal::OpAssign)
      fields << field("target", encode_value(typed.target, context, "Crystal::OpAssign.target (getter target, declared ASTNode, owner OpAssign, source src/compiler/crystal/syntax/ast.cr:1125)", "ASTNode"))
      fields << field("value", encode_value(typed.value, context, "Crystal::OpAssign.value (getter value, declared ASTNode, owner OpAssign, source src/compiler/crystal/syntax/ast.cr:1127)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::MultiAssign
      typed = node.as(Crystal::MultiAssign)
      fields << field("targets", encode_value(typed.targets, context, "Crystal::MultiAssign.targets (getter targets, declared Array(ASTNode), owner MultiAssign, source src/compiler/crystal/syntax/ast.cr:1164)", "Array(ASTNode)"))
      fields << field("values", encode_value(typed.values, context, "Crystal::MultiAssign.values (getter values, declared Array(ASTNode), owner MultiAssign, source src/compiler/crystal/syntax/ast.cr:1165)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::ReadInstanceVar
      typed = node.as(Crystal::ReadInstanceVar)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::ReadInstanceVar.obj (getter obj, declared ASTNode, owner ReadInstanceVar, source src/compiler/crystal/syntax/ast.cr:1219)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::And
      typed = node.as(Crystal::And)
      fields << field("left", encode_value(typed.left, context, "Crystal::And.left (getter left, declared ASTNode, owner BinaryOp, source src/compiler/crystal/syntax/ast.cr:1288)", "ASTNode"))
      fields << field("right", encode_value(typed.right, context, "Crystal::And.right (getter right, declared ASTNode, owner BinaryOp, source src/compiler/crystal/syntax/ast.cr:1289)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Or
      typed = node.as(Crystal::Or)
      fields << field("left", encode_value(typed.left, context, "Crystal::Or.left (getter left, declared ASTNode, owner BinaryOp, source src/compiler/crystal/syntax/ast.cr:1288)", "ASTNode"))
      fields << field("right", encode_value(typed.right, context, "Crystal::Or.right (getter right, declared ASTNode, owner BinaryOp, source src/compiler/crystal/syntax/ast.cr:1289)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Arg
      typed = node.as(Crystal::Arg)
      fields << field("default_value", encode_value(typed.default_value, context, "Crystal::Arg.default_value (getter default_value, declared ASTNode?, owner Arg, source src/compiler/crystal/syntax/ast.cr:1342)", "ASTNode?"))
      fields << field("restriction", encode_value(typed.restriction, context, "Crystal::Arg.restriction (getter restriction, declared ASTNode?, owner Arg, source src/compiler/crystal/syntax/ast.cr:1343)", "ASTNode?"))
      fields << field("parsed_annotations", encode_value(typed.parsed_annotations, context, "Crystal::Arg.parsed_annotations (getter parsed_annotations, declared Array(Annotation)?, owner Arg, source src/compiler/crystal/syntax/ast.cr:1345)", "Array(Annotation)?"))
      return fields
    end

    if node.class == Crystal::ProcNotation
      typed = node.as(Crystal::ProcNotation)
      fields << field("inputs", encode_value(typed.inputs, context, "Crystal::ProcNotation.inputs (getter inputs, declared Array(ASTNode)?, owner ProcNotation, source src/compiler/crystal/syntax/ast.cr:1382)", "Array(ASTNode)?"))
      fields << field("output", encode_value(typed.output, context, "Crystal::ProcNotation.output (getter output, declared ASTNode?, owner ProcNotation, source src/compiler/crystal/syntax/ast.cr:1383)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Def
      typed = node.as(Crystal::Def)
      fields << field("receiver", encode_value(typed.receiver, context, "Crystal::Def.receiver (getter receiver, declared ASTNode?, owner Def, source src/compiler/crystal/syntax/ast.cr:1424)", "ASTNode?"))
      fields << field("args", encode_value(typed.args, context, "Crystal::Def.args (getter args, declared Array(Arg), owner Def, source src/compiler/crystal/syntax/ast.cr:1426)", "Array(Arg)"))
      fields << field("double_splat", encode_value(typed.double_splat, context, "Crystal::Def.double_splat (getter double_splat, declared Arg?, owner Def, source src/compiler/crystal/syntax/ast.cr:1427)", "Arg?"))
      fields << field("body", encode_value(typed.body, context, "Crystal::Def.body (getter body, declared ASTNode, owner Def, source src/compiler/crystal/syntax/ast.cr:1428)", "ASTNode"))
      fields << field("block_arg", encode_value(typed.block_arg, context, "Crystal::Def.block_arg (getter block_arg, declared Arg?, owner Def, source src/compiler/crystal/syntax/ast.cr:1429)", "Arg?"))
      fields << field("return_type", encode_value(typed.return_type, context, "Crystal::Def.return_type (getter return_type, declared ASTNode?, owner Def, source src/compiler/crystal/syntax/ast.cr:1430)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Macro
      typed = node.as(Crystal::Macro)
      fields << field("args", encode_value(typed.args, context, "Crystal::Macro.args (getter args, declared Array(Arg), owner Macro, source src/compiler/crystal/syntax/ast.cr:1508)", "Array(Arg)"))
      fields << field("body", encode_value(typed.body, context, "Crystal::Macro.body (getter body, declared ASTNode, owner Macro, source src/compiler/crystal/syntax/ast.cr:1509)", "ASTNode"))
      fields << field("double_splat", encode_value(typed.double_splat, context, "Crystal::Macro.double_splat (getter double_splat, declared Arg?, owner Macro, source src/compiler/crystal/syntax/ast.cr:1510)", "Arg?"))
      fields << field("block_arg", encode_value(typed.block_arg, context, "Crystal::Macro.block_arg (getter block_arg, declared Arg?, owner Macro, source src/compiler/crystal/syntax/ast.cr:1511)", "Arg?"))
      return fields
    end

    if node.class == Crystal::Not
      typed = node.as(Crystal::Not)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Not.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::PointerOf
      typed = node.as(Crystal::PointerOf)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::PointerOf.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::SizeOf
      typed = node.as(Crystal::SizeOf)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::SizeOf.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::InstanceSizeOf
      typed = node.as(Crystal::InstanceSizeOf)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::InstanceSizeOf.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::AlignOf
      typed = node.as(Crystal::AlignOf)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::AlignOf.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::InstanceAlignOf
      typed = node.as(Crystal::InstanceAlignOf)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::InstanceAlignOf.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Out
      typed = node.as(Crystal::Out)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Out.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::OffsetOf
      typed = node.as(Crystal::OffsetOf)
      fields << field("offsetof_type", encode_value(typed.offsetof_type, context, "Crystal::OffsetOf.offsetof_type (getter offsetof_type, declared ASTNode, owner OffsetOf, source src/compiler/crystal/syntax/ast.cr:1625)", "ASTNode"))
      fields << field("offset", encode_value(typed.offset, context, "Crystal::OffsetOf.offset (getter offset, declared ASTNode, owner OffsetOf, source src/compiler/crystal/syntax/ast.cr:1626)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::VisibilityModifier
      typed = node.as(Crystal::VisibilityModifier)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::VisibilityModifier.exp (getter exp, declared ASTNode, owner VisibilityModifier, source src/compiler/crystal/syntax/ast.cr:1653)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::IsA
      typed = node.as(Crystal::IsA)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::IsA.obj (getter obj, declared ASTNode, owner IsA, source src/compiler/crystal/syntax/ast.cr:1683)", "ASTNode"))
      fields << field("const", encode_value(typed.const, context, "Crystal::IsA.const (getter const, declared ASTNode, owner IsA, source src/compiler/crystal/syntax/ast.cr:1684)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::RespondsTo
      typed = node.as(Crystal::RespondsTo)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::RespondsTo.obj (getter obj, declared ASTNode, owner RespondsTo, source src/compiler/crystal/syntax/ast.cr:1712)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::When
      typed = node.as(Crystal::When)
      fields << field("conds", encode_value(typed.conds, context, "Crystal::When.conds (getter conds, declared Array(ASTNode), owner When, source src/compiler/crystal/syntax/ast.cr:1757)", "Array(ASTNode)"))
      fields << field("body", encode_value(typed.body, context, "Crystal::When.body (getter body, declared ASTNode, owner When, source src/compiler/crystal/syntax/ast.cr:1758)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Case
      typed = node.as(Crystal::Case)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::Case.cond (getter cond, declared ASTNode?, owner Case, source src/compiler/crystal/syntax/ast.cr:1793)", "ASTNode?"))
      fields << field("whens", encode_value(typed.whens, context, "Crystal::Case.whens (getter whens, declared Array(When), owner Case, source src/compiler/crystal/syntax/ast.cr:1794)", "Array(When)"))
      fields << field("else", encode_value(typed.else, context, "Crystal::Case.else (getter else, declared ASTNode?, owner Case, source src/compiler/crystal/syntax/ast.cr:1795)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Select
      typed = node.as(Crystal::Select)
      fields << field("whens", encode_value(typed.whens, context, "Crystal::Select.whens (getter whens, declared Array(When), owner Select, source src/compiler/crystal/syntax/ast.cr:1829)", "Array(When)"))
      fields << field("else", encode_value(typed.else, context, "Crystal::Select.else (getter else, declared ASTNode?, owner Select, source src/compiler/crystal/syntax/ast.cr:1830)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::ClassDef
      typed = node.as(Crystal::ClassDef)
      fields << field("name", encode_value(typed.name, context, "Crystal::ClassDef.name (getter name, declared Path, owner ClassDef, source src/compiler/crystal/syntax/ast.cr:1942)", "Path"))
      fields << field("body", encode_value(typed.body, context, "Crystal::ClassDef.body (getter body, declared ASTNode, owner ClassDef, source src/compiler/crystal/syntax/ast.cr:1943)", "ASTNode"))
      fields << field("superclass", encode_value(typed.superclass, context, "Crystal::ClassDef.superclass (getter superclass, declared ASTNode?, owner ClassDef, source src/compiler/crystal/syntax/ast.cr:1944)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::ModuleDef
      typed = node.as(Crystal::ModuleDef)
      fields << field("name", encode_value(typed.name, context, "Crystal::ModuleDef.name (getter name, declared Path, owner ModuleDef, source src/compiler/crystal/syntax/ast.cr:1989)", "Path"))
      fields << field("body", encode_value(typed.body, context, "Crystal::ModuleDef.body (getter body, declared ASTNode, owner ModuleDef, source src/compiler/crystal/syntax/ast.cr:1990)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::AnnotationDef
      typed = node.as(Crystal::AnnotationDef)
      fields << field("name", encode_value(typed.name, context, "Crystal::AnnotationDef.name (getter name, declared Path, owner AnnotationDef, source src/compiler/crystal/syntax/ast.cr:2028)", "Path"))
      return fields
    end

    if node.class == Crystal::While
      typed = node.as(Crystal::While)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::While.cond (getter cond, declared ASTNode, owner While, source src/compiler/crystal/syntax/ast.cr:2060)", "ASTNode"))
      fields << field("body", encode_value(typed.body, context, "Crystal::While.body (getter body, declared ASTNode, owner While, source src/compiler/crystal/syntax/ast.cr:2061)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Until
      typed = node.as(Crystal::Until)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::Until.cond (getter cond, declared ASTNode, owner Until, source src/compiler/crystal/syntax/ast.cr:2093)", "ASTNode"))
      fields << field("body", encode_value(typed.body, context, "Crystal::Until.body (getter body, declared ASTNode, owner Until, source src/compiler/crystal/syntax/ast.cr:2094)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Generic
      typed = node.as(Crystal::Generic)
      fields << field("name", encode_value(typed.name, context, "Crystal::Generic.name (getter name, declared ASTNode, owner Generic, source src/compiler/crystal/syntax/ast.cr:2122)", "ASTNode"))
      fields << field("type_vars", encode_value(typed.type_vars, context, "Crystal::Generic.type_vars (getter type_vars, declared Array(ASTNode), owner Generic, source src/compiler/crystal/syntax/ast.cr:2123)", "Array(ASTNode)"))
      fields << field("named_args", encode_value(typed.named_args, context, "Crystal::Generic.named_args (getter named_args, declared Array(NamedArgument)?, owner Generic, source src/compiler/crystal/syntax/ast.cr:2124)", "Array(NamedArgument)?"))
      return fields
    end

    if node.class == Crystal::TypeDeclaration
      typed = node.as(Crystal::TypeDeclaration)
      fields << field("var", encode_value(typed.var, context, "Crystal::TypeDeclaration.var (getter var, declared ASTNode, owner TypeDeclaration, source src/compiler/crystal/syntax/ast.cr:2172)", "ASTNode"))
      fields << field("declared_type", encode_value(typed.declared_type, context, "Crystal::TypeDeclaration.declared_type (getter declared_type, declared ASTNode, owner TypeDeclaration, source src/compiler/crystal/syntax/ast.cr:2173)", "ASTNode"))
      fields << field("value", encode_value(typed.value, context, "Crystal::TypeDeclaration.value (getter value, declared ASTNode?, owner TypeDeclaration, source src/compiler/crystal/syntax/ast.cr:2174)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::UninitializedVar
      typed = node.as(Crystal::UninitializedVar)
      fields << field("var", encode_value(typed.var, context, "Crystal::UninitializedVar.var (getter var, declared ASTNode, owner UninitializedVar, source src/compiler/crystal/syntax/ast.cr:2218)", "ASTNode"))
      fields << field("declared_type", encode_value(typed.declared_type, context, "Crystal::UninitializedVar.declared_type (getter declared_type, declared ASTNode, owner UninitializedVar, source src/compiler/crystal/syntax/ast.cr:2219)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Rescue
      typed = node.as(Crystal::Rescue)
      fields << field("body", encode_value(typed.body, context, "Crystal::Rescue.body (getter body, declared ASTNode, owner Rescue, source src/compiler/crystal/syntax/ast.cr:2259)", "ASTNode"))
      fields << field("types", encode_value(typed.types, context, "Crystal::Rescue.types (getter types, declared Array(ASTNode)?, owner Rescue, source src/compiler/crystal/syntax/ast.cr:2260)", "Array(ASTNode)?"))
      return fields
    end

    if node.class == Crystal::ExceptionHandler
      typed = node.as(Crystal::ExceptionHandler)
      fields << field("body", encode_value(typed.body, context, "Crystal::ExceptionHandler.body (getter body, declared ASTNode, owner ExceptionHandler, source src/compiler/crystal/syntax/ast.cr:2293)", "ASTNode"))
      fields << field("rescues", encode_value(typed.rescues, context, "Crystal::ExceptionHandler.rescues (getter rescues, declared Array(Rescue)?, owner ExceptionHandler, source src/compiler/crystal/syntax/ast.cr:2294)", "Array(Rescue)?"))
      fields << field("else", encode_value(typed.else, context, "Crystal::ExceptionHandler.else (getter else, declared ASTNode?, owner ExceptionHandler, source src/compiler/crystal/syntax/ast.cr:2295)", "ASTNode?"))
      fields << field("ensure", encode_value(typed.ensure, context, "Crystal::ExceptionHandler.ensure (getter ensure, declared ASTNode?, owner ExceptionHandler, source src/compiler/crystal/syntax/ast.cr:2296)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::ProcLiteral
      typed = node.as(Crystal::ProcLiteral)
      fields << field("def", encode_value(typed.def, context, "Crystal::ProcLiteral.def (getter def, declared Def, owner ProcLiteral, source src/compiler/crystal/syntax/ast.cr:2345)", "Def"))
      return fields
    end

    if node.class == Crystal::ProcPointer
      typed = node.as(Crystal::ProcPointer)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::ProcPointer.obj (getter obj, declared ASTNode?, owner ProcPointer, source src/compiler/crystal/syntax/ast.cr:2368)", "ASTNode?"))
      fields << field("args", encode_value(typed.args, context, "Crystal::ProcPointer.args (getter args, declared Array(ASTNode), owner ProcPointer, source src/compiler/crystal/syntax/ast.cr:2370)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::Union
      typed = node.as(Crystal::Union)
      fields << field("types", encode_value(typed.types, context, "Crystal::Union.types (getter types, declared Array(ASTNode), owner Union, source src/compiler/crystal/syntax/ast.cr:2408)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::Return
      typed = node.as(Crystal::Return)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Return.exp (getter exp, declared ASTNode?, owner ControlExpression, source src/compiler/crystal/syntax/ast.cr:2467)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Break
      typed = node.as(Crystal::Break)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Break.exp (getter exp, declared ASTNode?, owner ControlExpression, source src/compiler/crystal/syntax/ast.cr:2467)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Next
      typed = node.as(Crystal::Next)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Next.exp (getter exp, declared ASTNode?, owner ControlExpression, source src/compiler/crystal/syntax/ast.cr:2467)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Yield
      typed = node.as(Crystal::Yield)
      fields << field("exps", encode_value(typed.exps, context, "Crystal::Yield.exps (getter exps, declared Array(ASTNode), owner Yield, source src/compiler/crystal/syntax/ast.cr:2509)", "Array(ASTNode)"))
      fields << field("scope", encode_value(typed.scope, context, "Crystal::Yield.scope (getter scope, declared ASTNode?, owner Yield, source src/compiler/crystal/syntax/ast.cr:2510)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::Include
      typed = node.as(Crystal::Include)
      fields << field("name", encode_value(typed.name, context, "Crystal::Include.name (getter name, declared ASTNode, owner Include, source src/compiler/crystal/syntax/ast.cr:2543)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Extend
      typed = node.as(Crystal::Extend)
      fields << field("name", encode_value(typed.name, context, "Crystal::Extend.name (getter name, declared ASTNode, owner Extend, source src/compiler/crystal/syntax/ast.cr:2570)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::LibDef
      typed = node.as(Crystal::LibDef)
      fields << field("name", encode_value(typed.name, context, "Crystal::LibDef.name (getter name, declared Path, owner LibDef, source src/compiler/crystal/syntax/ast.cr:2597)", "Path"))
      fields << field("body", encode_value(typed.body, context, "Crystal::LibDef.body (getter body, declared ASTNode, owner LibDef, source src/compiler/crystal/syntax/ast.cr:2599)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::FunDef
      typed = node.as(Crystal::FunDef)
      fields << field("args", encode_value(typed.args, context, "Crystal::FunDef.args (getter args, declared Array(Arg), owner FunDef, source src/compiler/crystal/syntax/ast.cr:2630)", "Array(Arg)"))
      fields << field("return_type", encode_value(typed.return_type, context, "Crystal::FunDef.return_type (getter return_type, declared ASTNode?, owner FunDef, source src/compiler/crystal/syntax/ast.cr:2631)", "ASTNode?"))
      fields << field("body", encode_value(typed.body, context, "Crystal::FunDef.body (getter body, declared ASTNode?, owner FunDef, source src/compiler/crystal/syntax/ast.cr:2632)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::TypeDef
      typed = node.as(Crystal::TypeDef)
      fields << field("type_spec", encode_value(typed.type_spec, context, "Crystal::TypeDef.type_spec (getter type_spec, declared ASTNode, owner TypeDef, source src/compiler/crystal/syntax/ast.cr:2681)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::CStructOrUnionDef
      typed = node.as(Crystal::CStructOrUnionDef)
      fields << field("body", encode_value(typed.body, context, "Crystal::CStructOrUnionDef.body (getter body, declared ASTNode, owner CStructOrUnionDef, source src/compiler/crystal/syntax/ast.cr:2712)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::EnumDef
      typed = node.as(Crystal::EnumDef)
      fields << field("name", encode_value(typed.name, context, "Crystal::EnumDef.name (getter name, declared Path, owner EnumDef, source src/compiler/crystal/syntax/ast.cr:2740)", "Path"))
      fields << field("members", encode_value(typed.members, context, "Crystal::EnumDef.members (getter members, declared Array(ASTNode), owner EnumDef, source src/compiler/crystal/syntax/ast.cr:2741)", "Array(ASTNode)"))
      fields << field("base_type", encode_value(typed.base_type, context, "Crystal::EnumDef.base_type (getter base_type, declared ASTNode?, owner EnumDef, source src/compiler/crystal/syntax/ast.cr:2742)", "ASTNode?"))
      return fields
    end

    if node.class == Crystal::ExternalVar
      typed = node.as(Crystal::ExternalVar)
      fields << field("type_spec", encode_value(typed.type_spec, context, "Crystal::ExternalVar.type_spec (getter type_spec, declared ASTNode, owner ExternalVar, source src/compiler/crystal/syntax/ast.cr:2775)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Alias
      typed = node.as(Crystal::Alias)
      fields << field("name", encode_value(typed.name, context, "Crystal::Alias.name (getter name, declared Path, owner Alias, source src/compiler/crystal/syntax/ast.cr:2802)", "Path"))
      fields << field("value", encode_value(typed.value, context, "Crystal::Alias.value (getter value, declared ASTNode, owner Alias, source src/compiler/crystal/syntax/ast.cr:2803)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Metaclass
      typed = node.as(Crystal::Metaclass)
      fields << field("name", encode_value(typed.name, context, "Crystal::Metaclass.name (getter name, declared ASTNode, owner Metaclass, source src/compiler/crystal/syntax/ast.cr:2830)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Cast
      typed = node.as(Crystal::Cast)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::Cast.obj (getter obj, declared ASTNode, owner Cast, source src/compiler/crystal/syntax/ast.cr:2854)", "ASTNode"))
      fields << field("to", encode_value(typed.to, context, "Crystal::Cast.to (getter to, declared ASTNode, owner Cast, source src/compiler/crystal/syntax/ast.cr:2855)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::NilableCast
      typed = node.as(Crystal::NilableCast)
      fields << field("obj", encode_value(typed.obj, context, "Crystal::NilableCast.obj (getter obj, declared ASTNode, owner NilableCast, source src/compiler/crystal/syntax/ast.cr:2886)", "ASTNode"))
      fields << field("to", encode_value(typed.to, context, "Crystal::NilableCast.to (getter to, declared ASTNode, owner NilableCast, source src/compiler/crystal/syntax/ast.cr:2887)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::TypeOf
      typed = node.as(Crystal::TypeOf)
      fields << field("expressions", encode_value(typed.expressions, context, "Crystal::TypeOf.expressions (getter expressions, declared Array(ASTNode), owner TypeOf, source src/compiler/crystal/syntax/ast.cr:2918)", "Array(ASTNode)"))
      return fields
    end

    if node.class == Crystal::Annotation
      typed = node.as(Crystal::Annotation)
      fields << field("path", encode_value(typed.path, context, "Crystal::Annotation.path (getter path, declared Path, owner Annotation, source src/compiler/crystal/syntax/ast.cr:2943)", "Path"))
      fields << field("args", encode_value(typed.args, context, "Crystal::Annotation.args (getter args, declared Array(ASTNode), owner Annotation, source src/compiler/crystal/syntax/ast.cr:2944)", "Array(ASTNode)"))
      fields << field("named_args", encode_value(typed.named_args, context, "Crystal::Annotation.named_args (getter named_args, declared Array(NamedArgument)?, owner Annotation, source src/compiler/crystal/syntax/ast.cr:2945)", "Array(NamedArgument)?"))
      return fields
    end

    if node.class == Crystal::MacroExpression
      typed = node.as(Crystal::MacroExpression)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::MacroExpression.exp (getter exp, declared ASTNode, owner MacroExpression, source src/compiler/crystal/syntax/ast.cr:2983)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::MacroVerbatim
      typed = node.as(Crystal::MacroVerbatim)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::MacroVerbatim.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::MacroIf
      typed = node.as(Crystal::MacroIf)
      fields << field("cond", encode_value(typed.cond, context, "Crystal::MacroIf.cond (getter cond, declared ASTNode, owner MacroIf, source src/compiler/crystal/syntax/ast.cr:3041)", "ASTNode"))
      fields << field("then", encode_value(typed.then, context, "Crystal::MacroIf.then (getter then, declared ASTNode, owner MacroIf, source src/compiler/crystal/syntax/ast.cr:3042)", "ASTNode"))
      fields << field("else", encode_value(typed.else, context, "Crystal::MacroIf.else (getter else, declared ASTNode, owner MacroIf, source src/compiler/crystal/syntax/ast.cr:3043)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::MacroFor
      typed = node.as(Crystal::MacroFor)
      fields << field("vars", encode_value(typed.vars, context, "Crystal::MacroFor.vars (getter vars, declared Array(Var), owner MacroFor, source src/compiler/crystal/syntax/ast.cr:3083)", "Array(Var)"))
      fields << field("exp", encode_value(typed.exp, context, "Crystal::MacroFor.exp (getter exp, declared ASTNode, owner MacroFor, source src/compiler/crystal/syntax/ast.cr:3084)", "ASTNode"))
      fields << field("body", encode_value(typed.body, context, "Crystal::MacroFor.body (getter body, declared ASTNode, owner MacroFor, source src/compiler/crystal/syntax/ast.cr:3085)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::MacroVar
      typed = node.as(Crystal::MacroVar)
      fields << field("exps", encode_value(typed.exps, context, "Crystal::MacroVar.exps (getter exps, declared Array(ASTNode)?, owner MacroVar, source src/compiler/crystal/syntax/ast.cr:3116)", "Array(ASTNode)?"))
      return fields
    end

    if node.class == Crystal::Splat
      typed = node.as(Crystal::Splat)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::Splat.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::DoubleSplat
      typed = node.as(Crystal::DoubleSplat)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::DoubleSplat.exp (getter exp, declared ASTNode, owner UnaryExpression, source src/compiler/crystal/syntax/ast.cr:1558)", "ASTNode"))
      return fields
    end

    if node.class == Crystal::Asm
      typed = node.as(Crystal::Asm)
      fields << field("outputs", encode_value(typed.outputs, context, "Crystal::Asm.outputs (getter outputs, declared Array(AsmOperand)?, owner Asm, source src/compiler/crystal/syntax/ast.cr:3228)", "Array(AsmOperand)?"))
      fields << field("inputs", encode_value(typed.inputs, context, "Crystal::Asm.inputs (getter inputs, declared Array(AsmOperand)?, owner Asm, source src/compiler/crystal/syntax/ast.cr:3229)", "Array(AsmOperand)?"))
      return fields
    end

    if node.class == Crystal::AsmOperand
      typed = node.as(Crystal::AsmOperand)
      fields << field("exp", encode_value(typed.exp, context, "Crystal::AsmOperand.exp (getter exp, declared ASTNode, owner AsmOperand, source src/compiler/crystal/syntax/ast.cr:3266)", "ASTNode"))
      return fields
    end

    fields
  end
end
