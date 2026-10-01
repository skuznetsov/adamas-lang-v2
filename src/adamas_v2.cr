# TODO: Write documentation for `AdamasV2`
module AdamasV2
  VERSION = "0.1.0"
end

require "./adamas_v2/frontend/source_revision"
require "./adamas_v2/frontend/source_span"
require "./adamas_v2/frontend/node_ref"
require "./adamas_v2/frontend/raw_byte_range"
require "./adamas_v2/frontend/lex_item"
require "./adamas_v2/frontend/lexer"
require "./adamas_v2/frontend/syntax_node"
require "./adamas_v2/frontend/parser_types"
require "./adamas_v2/frontend/token_cursor"
require "./adamas_v2/frontend/parse_session"
require "./adamas_v2/frontend/nominal_declaration_parser"
require "./adamas_v2/frontend/parser"
require "./adamas_v2/semantic/nominal_index"
require "./adamas_v2/native/scalar_ir"
require "./adamas_v2/native/scalar_program"
require "./adamas_v2/native/scalar_lowering"
require "./adamas_v2/native/scalar_function_lowering"
require "./adamas_v2/native/llvm_scalar_backend"
require "./adamas_v2/native/native_slice"
