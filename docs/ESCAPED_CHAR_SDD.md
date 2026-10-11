# Escaped Character Literal Syntax

Status: VERIFIED within the tested lexer, source-shape, source-index, and integrated regression scope.

This SDD records the escaped-character slice alongside the existing raw-character SDD. The tested worktree used base HEAD d0f93083ee3c6c8caa7912495dc7f1479894fd32 plus the explicitly bound, uncommitted feature files listed in the evidence packet. The results do not describe a clean committed HEAD.

## Admitted behavior

A character literal may contain one raw Unicode scalar or one of the eleven ordinary Crystal 1.21.1 escapes: backslash-backslash, backslash-apostrophe, backslash-a, backslash-b, backslash-e, backslash-f, backslash-n, backslash-r, backslash-t, backslash-v, and backslash-0. Each spelling decodes to its measured scalar value and produces one CharLiteral. The source span includes both delimiters, and the leaf validator binds the decoded value to those exact source bytes.

The focused parser tests also exercise escaped NUL through prefix-not and named-value source indexes, and escaped apostrophe through admitted IfChain and assignment-RHS source indexes. Shape mutation controls reject a wrong decoded value and a truncated source span. Six malformed escaped forms produce one lexical error, point the diagnostic to the opening quote, publish no Char token or parse tree, and preserve the complete tested source extent through EOF.

## Rejected and unverified behavior

Four-digit and braced Unicode character escapes remain Unsupported without a tree. General String escape syntax and octal character escapes are outside this slice. The raw-only Char Pin projection still refuses escaped spellings, including escaped NUL; no escaped-Char Pin AST comparison was performed. Character typing, execution, native lowering, and semantics are not established. The passing Adamas v2 suite under pinned Crystal 1.21.1 is regression evidence for this checkout, not proof of general Crystal compatibility.

The separate Begin/Rescue wire guard remains refusal-only. Its earlier parser probe stopped before Begin at byte 222 on the pre-escaped-Char source state. A fresh source-faithful Begin/Rescue parser falsifier is still pending; this SDD does not claim Begin parser support.

## Verification and scope

The focused gate passed 42 examples with zero failures, errors, or pending examples. Its three-example replay of the original escaped-NUL failure now completes at byte span [43,47), decodes byte 0, and matches the source; raw ASCII and multibyte controls also complete. The raw-only projection refusal check passed.

The current V5 epoch gate passed seven isolated Python checks against the 55-source, 77-kind map. It covered the loader, selected Alias projection and historical-epoch route, named-call projection, Alias wire, Begin wire guard, and raw-only Char projection. The historical Alias fixtures remain bound to their historical epoch; the bridge check verifies the active-route mismatch and builds no candidate graphs. This gate does not grant escaped Char Pin authority or widen the schema kind domain.

The final integrated Crystal gate passed the nine changed-format paths and the 135-file spec roster: 1,670 examples, zero failures, zero errors, and zero pending. The evidence packet records the exact result and step receipts, current source hashes, snapshots, and the independent root audits. The root verdict is ROBUST within the declared lexical, source/value/span, source-index, refusal, current-epoch, and regression scope.

## Refresh, rollback, and next falsifier

Rerun the focused gate when the escaped-character scanner, shape validator, source-index consumers, relevant specs, or runtime binding changes. Rerun the V5 epoch gate when the map, schema/loader, constructor or validator dependency, checker, fixtures, or runtime binding changes. Rerun the integrated Crystal roster after any implementation, fixture, or spec change. Exact commands and child arguments are preserved in the referenced execution receipts; Python children used isolated mode, no site packages, and unique fresh pycache prefixes.

Treat the feature as one atomic source/map/loader/checker/fixture/docs change. A rollback must restore a coherent prior code and map epoch while retaining immutable historical receipts and fixture roots. The next parser falsifier is a fresh source-faithful Begin/Rescue case after the escaped-Char prerequisite; Unicode character escapes and escaped-Char Pin parity remain separate open frontiers.
