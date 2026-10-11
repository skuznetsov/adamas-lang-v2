# Frontier SDD: Begin/Rescue V5 wire guard

Date: 2026-10-11

Status: **VERIFIED within the direct V5 decoder guard and declared Alias regression scope.** This closes only the fail-closed transport guard; it does not implement Begin/Rescue or Char.

Tested source state: base HEAD `b300d2a4190810db6089c9b3c182327c33824df4` plus the exact public wire, checker, and held-fixture bytes indexed in the [evidence packet](../.landmark/evidence/begin-rescue-wire-guard.json). No Crystal source or schema/serializer admission changed in this slice.

## Problem and boundary

`wire.py::_validate_tree` builds its accepted kind set from the caller-supplied schema domain. Before the guard, a valid held `TypeAlias` artifact was accepted after being retagged as `BeginRescue` under a caller-supplied domain that included that name. A kind name alone does not authenticate a family’s source ownership or topology.

The public decoder now refuses any of those three kinds with the exact error `Begin/Rescue transport is guard-only in this V5 wire profile`, even when a caller extends the schema domain. The unchanged held `TypeAlias` remains accepted. The applied guard, after common node/topology/span checks and before family validators, is:

```python
# A caller may extend its schema domain with Begin/Rescue kind names, but
# this wire profile does not transport them.
# Keep the decoder fail-closed until their source-authenticated family
# validator and serializer are implemented together.
begin_rescue_kinds = {"BeginRescue", "RescueArm", "RescueTypeList"}
if any(node["kind"] in begin_rescue_kinds for node in nodes):
    raise CandidateWireError("Begin/Rescue transport is guard-only in this V5 wire profile")
```

This does not admit these names into the checked-in 77-kind V5 map, serializer, frontend, or source epoch. It does not validate Begin/Rescue owners or spans and establishes no Pin parity, parsing, exception semantics, runtime behavior, or bootstrap support.

## Falsifier and verification

The strongest counterexample is a valid old artifact whose only changed node field is one of the three names, paired with a caller schema that lists the name. Acceptance, or refusal for an unrelated malformed field instead of the exact guard error, falsifies the guard. The unchanged TypeAlias positive must continue to pass.

At the public tested source state:

- The baseline checker against the unchanged decoder exited 1 on its first mutation: `BeginRescue` was accepted. The run stopped there and does not establish baseline outcomes for the later two mutations. Raw stderr was 571 bytes, SHA-256 `1cd06c78d5b4bb94c5bbfe7b0ca0628131d076e842794723e58eefe51ecc19ac`; stdout was empty. This is the direct RED.
- After the guard, the new checker exited 0: it accepted the held TypeAlias, then refused all three caller-domain names with the exact message. Its 611-byte stdout has SHA-256 `963d59a206fbef8f5e2e2066bcbc454f8c71dd7206c437db8db09483f664b393`; stderr was empty.
- The existing TypeAlias V5 wire check exited 0 (2 admitted forms, 11 source/shape/owner refusals; stdout SHA-256 `674e2123134fc829e774d6a5771c478ce60145ed1159bce3632ad736f9f82f34`). The selected Pin projection check exited 0 (2 fixtures, 5 source-owned helper controls; stdout SHA-256 `d6dc6a3ca7d05b9db36b6f89bbdb76b6f12973165ef5bc3e7603560cb318c93f`). All three GREEN checks had empty stderr.

The exact three-check roster was run as separate children from the repository root with `/opt/homebrew/Caskroom/miniconda/base/bin/python3.12 -I -B -S`, followed by respectively `spec/frontend/check_begin_rescue_wire_guard.py`, `spec/frontend/check_type_alias_wire.py`, and `spec/frontend/check_type_alias_pin_projection.py`. The root independently re-read the raw streams and receipts and returned **ROBUST** for the direct decoder refusal, the held TypeAlias positive, and these two Alias regressions. The evidence packet indexes the raw files; the packet itself is not proof.

The source-parser frontier is separate from this decoder guard. The historical post-Char probe stopped at `components << path_value` at byte 537 before Begin and did not establish controls; binary `<<` syntax has since passed within its bounded source-owned scope. The latest fresh run of the unchanged four fixtures at clean HEAD `8aeffc9837959e6cb9c486e9de905e0955b6e4c1` is `CONTROLS_NOT_ESTABLISHED`: all four examples are tree-free `Unsupported`. The two controls and method positive stop at `[688,703)` with `UnsupportedSyntax: named call arguments in attached block bodies are outside the parser slice`; the assignment positive stops at Begin `[661,666)` with `UnsupportedSyntax: keyword expression is outside the method expression slice`. Because the matched controls did not complete, this is not a Begin-specific parser RED. The current return pointer is attached-block named-call ownership; rerun the same fixtures after that context is admitted, and require both controls to complete and both positives to reach their Begin spans before interpreting Begin behavior. See the [post-shift source-frontier evidence](../.landmark/evidence/begin-rescue-source-frontier-post-shift.json); the earlier [post-Char record](../.landmark/evidence/begin-rescue-source-frontier-post-char.json) remains historical.

## Risk, rollback, and decay

This is a **CAUTION** wire-compatibility guard. Mechanically reverting this refusal block restores the recorded unvalidated acceptance of caller-added names. Admitting Begin/Rescue capability requires a separate DoD that adds source-authenticated family validation and serializer support together; widening the schema alone is insufficient.

Refresh this evidence if the wire validator/loader, this checker or its fixtures, the Alias checker/normalizer/comparator/SourceIndex, the V5 schema/map, or the Python runtime/execution environment changes. Documentation-only edits do not constitute a rerun. The separate parser frontier currently stops at attached-block named-call ownership; the latest unchanged-fixture probe classifies its four outcomes as `CONTROLS_NOT_ESTABLISHED`. This guard does not implement that parser context or close S1/bootstrap.
