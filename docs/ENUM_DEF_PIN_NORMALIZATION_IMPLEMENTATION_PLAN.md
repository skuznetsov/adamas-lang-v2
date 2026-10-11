# EnumDef Component Mapping: Integration Plan

Status: **PROPOSED; public mapper integration is not verified.** Keep the admitted component slice separate from whole-member support.

## Exact public ownership

- `tools/candidate/source_closure_ast_comparison/definition_mapping.py`: source-byte Enum/member inventory, owner/profile checks, and Pin EnumDef/Arg construction.
- `tools/candidate/source_closure_ast_comparison/constructor_mapping.py`: dispatch `EnumDef` and `EnumMember` through the existing definition family. Preserve `_adamas_source_closure_{name}` module-cache names.
- `spec/frontend/fixtures/enum_def_pin_normalization/`: exact four historical fixture files; copy byte-for-byte and retain their raw-map/capture authority.
- `spec/frontend/check_enum_def_pin_normalization.py`: portable root-relative checker using the live mapper; no private `install_mapper` hook.
- `docs/ENUM_DEF_PIN_NORMALIZATION_SDD.md`, this plan, and `.landmark/evidence/enum-def-pin-normalization.json`: scope, evidence, and decay only.

No schema reseal, source grammar, wire validator, generic nominal completeness, Pin emitter, or Map/Enum semantic change is included.

## Verification

Run only after Case commit and public mapper integration. The command is `python3.12 -I -B -S -X pycache_prefix=<fresh-owned-prefix> spec/frontend/check_enum_def_pin_normalization.py` inside a fresh root-reviewed bounded snapshot/supervisor (20 seconds; combined stdout/stderr cap 1 MiB). Expected signal: one exact PASS line after all positives and falsifiers; zero stderr; complete child receipt and absent owned process group/cache prefix; unchanged before/after input snapshot. The checker must authenticate the historical full candidate before component mapping and must reject the live-map substitution with no tree. It must compare only the exact EnumDef component to the immutable Pin subtree, while checking the unchanged full-member probe separately. No execution is authorized by this draft.

The private GREEN04 receipt is not a substitute: it imported the private mapper copy into the normalizer. Public verification needs the normalizer's production `_adamas_source_closure_` module family and a new snapshot bound to the final public source/checker bytes.

## Adversary and rollback

Falsifiers include wire-valid omission of a member; changed enum/member name or span; duplicate/unsupported member source; old final-character `end_location`; omission/overclaim of component roles; helper-level owner reroot and missing closing LF; changed capture digest; current-map substitution; and a full-member result that stops at the EnumDef. The positive must retain the full candidate with its later siblings. Whole EnumDef omission and whole-file parity remain explicitly open.

If the positive or a guard fails, revert the two mapper files, checker, four fixtures, and these docs/evidence as one feature change. Preserve unrelated Case work and historical RED evidence. A change to any bound input reopens this integration result.
