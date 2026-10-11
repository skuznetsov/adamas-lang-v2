# adamas_v2

Adamas v2 is an experimental compiler project targeting Crystal 1.21.1. Its current implementation includes bounded frontend syntax, a one-unit nominal index, a bounded project-scoped nominal inventory and path query, and an executable native scalar subset. General semantic resolution, complete Crystal and standard-library compatibility, and the `S0 → S1 → S2 → S3` bootstrap remain open. See [FEATURES.md](FEATURES.md) for admitted capability and evidence scopes, and [BOOTSTRAP_SDD.md](docs/BOOTSTRAP_SDD.md) for the ordered implementation frontier.

## Installation

Use Crystal 1.21.1 and install the project's Shards dependencies with `shards install`.

## Usage

This is a compiler development project, not a general-purpose Crystal compiler. Check [FEATURES.md](FEATURES.md) before relying on a syntax or runtime capability; behavior outside the recorded slices remains unsupported or unverified.

## Development

Run the suite with `crystal spec` or target a spec file with `crystal spec path/to/spec.cr`. Check formatting for changed Crystal files with `crystal tool format --check path/to/file.cr`.

The current development goal remains full Crystal 1.21.1 compatibility and bootstrap. Follow the ordered source-closure and semantic frontiers in [BOOTSTRAP_SDD.md](docs/BOOTSTRAP_SDD.md); the bounded Case visibility work and its verification are recorded in the [Case visibility evidence packet](.landmark/evidence/case-when-visibility-method.json).

## Contributing

1. Fork the repository.
2. Create a feature branch (`git checkout -b my-new-feature`).
3. Commit the change with its relevant tests and documentation.
4. Push the branch and open a pull request.

## Contributors

- Sergey Kuznetsov - creator and maintainer
