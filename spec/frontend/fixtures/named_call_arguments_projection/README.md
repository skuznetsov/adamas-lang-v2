# Named-call projection fixtures

This directory contains five byte-identical held immutable JSON artifacts copied from previously audited outputs. The package preserves those exact artifact bytes and their original source and capture identities.

The two V5 candidate artifacts came from the dedicated fixture Parser/MemberSerializer step. Their full serialized `capture` objects are retained as emitted. The related origin receipt is historical: at that receipt, normalization stopped at `UnsupportedMethodSignature`. These artifacts therefore establish the recorded parser/serializer output and transport checks only; they do not establish current normalization, a fresh VerifiedView/CaptureRunner lineage, or candidate-to-Pin parity. The two Pin artifacts are separate full-root outputs for the same checked-in source fixtures.

The nominal-index artifact is an authentic V4 source-closure output retained under its original V4 schema and source-closure identity as a positional/no-selector control. It is not relabeled as V5.

`manifest.json` is a lineage index for the artifacts, their source files, and their historical producer receipts. The active checker independently verifies artifact bytes, schema identity, and checked-in source path/size/hash; the manifest does not grant authority by itself. Because the fixture payloads and their relative source identities are included in the repository, the checks can run from a fresh checkout without access to the original `/private/tmp` outputs. Tampering with payload bytes or changing the source fixture identity is detected by those independent checks.
