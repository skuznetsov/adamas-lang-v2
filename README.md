# adamas_v2

Adamas v2 is an experimental compiler project targeting Crystal 1.21.1. Its current implementation includes bounded lexer, parser, and native-scalar slices, including primitive comparison chains, top-level typed `Int32`/`Bool` functions, plain one-line strings and top-level `require`, syntax-only nominal declarations, and a bounded nominal index over one captured source unit. The index inventories ordered module/class/struct/enum contributions and answers exact direct-namespace queries; unresolved parents, ambient generic headers, and required units remain `Unknown`. `require` syntax does not resolve or load files, and `TypeContext` queries remain unimplemented. These capabilities are admitted only at their recorded evidence scopes; the index is not general name/type/method resolution or native lowering ([nominal-index evidence](.landmark/evidence/nominal-index.json)). The parser ownership extraction is **VERIFIED** only at its bounded preservation checks ([parser-modularity evidence](.landmark/evidence/parser-modularity.json)); complete parser coverage remains open. The next return pointer is full-file `SourceSpan` work, while compiler-source parsing and wider project closure remain open. Full Crystal language/standard-library compatibility and `S0 → S1 → S2 → S3` bootstrap remain the goal, not an admitted result; see the [Frontier SDD](docs/FRONTIER_SDD.md).

## Installation

TODO: Write installation instructions here

## Usage

TODO: Write usage instructions here

## Development

TODO: Write development instructions here

## Contributing

1. Fork it (<https://github.com/your-github-user/adamas_v2/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Sergey Kuznetsov](https://github.com/your-github-user) - creator and maintainer
