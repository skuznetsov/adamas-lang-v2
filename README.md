# adamas_v2

Adamas v2 is an experimental compiler project targeting Crystal 1.21.1. Its current implementation includes bounded lexer, parser, and native-scalar slices, including primitive comparison chains, top-level typed `Int32`/`Bool` functions, plain one-line strings and top-level `require`, and syntax-only module/class/struct/enum declarations. These capabilities are admitted only at their recorded evidence scopes; `require` syntax does not resolve or load files, and nominal declarations do not enter semantic resolution or native lowering. The next proposed step is a bounded semantic index consuming one `Complete ParseResult` with its source revision/arena, for declaration inventory and direct namespace queries over that one captured source unit. It resolves only narrow declaration prefixes, preserves `require` without loading it, and does not implement general name/type/method resolution. Wider project closure remains Unknown. Full Crystal language/standard-library compatibility and `S0 → S1 → S2 → S3` bootstrap remain open; see the [Frontier SDD](docs/FRONTIER_SDD.md).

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
