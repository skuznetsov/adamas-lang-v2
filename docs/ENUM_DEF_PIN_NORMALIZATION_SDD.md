# EnumDef Pin Component Mapping

Status: **PROPOSED for public integration; private component draft only.** The private GREEN04 run passed its component checks with a privately loaded mapper draft. It does not verify the public mapper integration.

## Admitted slice

Map a bare `EnumDef` as an ordered direct child of the final `NominalBody` under the root `ModuleDef`, with no base type. This checks the candidate graph's structural owner corridor; it does not establish source authentication for a general root-module header/end or general module ownership. The EnumDef need not be the NominalBody's only child. The historical full member contains later siblings, and those siblings remain in the positive full candidate.

The admitted source form is deliberately closed: a header at exactly two spaces, `enum ` followed by one ASCII uppercase-start constant identifier and LF; a nonempty body containing only blank LF lines or unique bare ASCII uppercase-start member identifiers at exactly four spaces, each LF-terminated; then exactly two-space `end` with no trailing text and a terminating LF. The EnumDef owns its exact header-through-end span and source end token. Candidate member count, order, name and token spans must match an independent source-byte inventory. Base types, aliases, assigned values, comments, nested syntax, duplicate names, tabs, CRLF, whitespace-only blank lines, and other Enum forms refuse. Omission of the entire source-authored EnumDef remains open.

For each bare member, the immutable Pin 1.21.1 AST establishes `Arg.location` and `Arg.end_location` at the identifier's start; `name_size` holds its byte width and `name_location` is null. The negative comparator control puts `end_location` at the final character and must fail at the exact endpoint field.

## Authority and evidence boundary

The fixtures are the unchanged historical candidate, raw V5 map, source bytes, and full Pin graph. The candidate is first authenticated against its exact raw-map digest and source binding. The component mapper then uses the authenticated full graph and its actual parent context; the serialized EnumDef alone is compared to the exact EnumDef subtree extracted from Pin. This is component evidence, not full-member normalization, full Pin graph parity, enum semantic validation, or bootstrap evidence.

The private GREEN04 checker injected the private mapper module into the existing normalizer. It passed the component comparison, exact node-owned role accounting and omission/overclaim controls, plus profile, source-inventory, owner and authority refusals. This does not establish that the public mapper files are integrated or that the portable public checker passes. The historical valid RED remains a typed, tree-free `ConstructorMappingNotImplemented` refusal at EnumDef. GREEN01 was invalid setup (the pruned synthetic positive failed strict wire on omitted If/elsif nodes); GREEN02 reached mapping and found the real endpoint mismatch; GREEN03 reached a correct component comparison but failed the checker’s role expectation because its expected edge ownership was wrong; GREEN04 is the first private component pass.

A separate unchanged full-member normalization probe advanced beyond the EnumDef, but the exact later issue code and path were not recorded. Do not infer or publish them. It remains a typed, tree-free frontier, not a full-member pass. A wire-valid omission of one EnumMember is checked against source inventory. A helper-level graph reroot and helper-level no-final-LF source control test the mapper boundary only; neither is a wire-authenticated mutation. No whole-EnumDef omission guard is claimed.

## Public integration DoD

After the Case change is committed and the mapper patch is reviewed, the portable checker must run against the live production module cache using repository-relative imports and these exact fixtures. On a fresh, root-audited bounded input snapshot it must show: strict historical wire authentication; equality between the mapped component and the exact Pin EnumDef subtree; exact component role accounting excluding the parent's incoming edge; rejection of a wire-valid member omission; refusal of helper-level no-LF and reroot controls; rejection of current-map substitution and changed capture digest; and an unchanged full-member result that is either complete with full equality or tree-free typed refusal beyond EnumDef. It must not weaken generic completeness or change fixture authority to force a result.

The public checker is intended to run as `python3.12 -I -B -S -X pycache_prefix=<fresh-owned-prefix> spec/frontend/check_enum_def_pin_normalization.py`, through the existing reviewed bounded supervisor (20 seconds, combined output at most 1 MiB, owned process-group cleanup). Prepare and audit a fresh snapshot before each run; the old GREEN04 run and its private mapper bytes cannot be reused as public integration evidence.

## Risk and rollback

The main risk is promoting one subtree comparison into whole-member ownership or Pin parity. Keep the full candidate wire-authenticated, derive the member inventory from source bytes, account for component-owned roles exactly, and label reroot/no-LF controls as helper-level. If public integration fails, roll back the two mapper changes, checker, fixture copies, SDD/plan and evidence atomically; retain the historical RED and all unrelated Case work. Reopen dependent claims when any bound mapper, checker, fixture, raw map, source, Pin schema, or runtime/toolchain bytes change.
