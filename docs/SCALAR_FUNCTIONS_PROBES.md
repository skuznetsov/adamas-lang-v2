# Canonical S0 function probe index

Status: curated canonical probe index. It identifies external retained probe sources and logs by exact path and hash; it makes no candidate compatibility claim.

## Identity and invocation

`python3 scripts/prepare_oracle.py --verify --manifest tools/oracle/oracle-manifest.json` exited 0 and returned `verified: true`. Its compiler version output is Crystal 1.21.1 at commit `73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef`, LLVM 22.1.8, target `aarch64-apple-darwin25.6.0`. The manifest pins the codeload source archive SHA-256 `93a628891ec19e3f8055940910be1903fd89097b31a847bf672751241fdc6b57`.

Every canonical log below was produced by the pinned binary at:

`/Users/sergey/Projects/Adamas/adamas_v2/.cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal`

Binary SHA-256: `5f590888d9d47b135afb1c3947c143b29ba3c10f89baabd6596bf215e1e44b88`.

Each run used `CRYSTAL_PATH=<canonical-source>/lib:<canonical-source>/src`, `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`, `DEVELOPER_DIR=/Library/Developer/CommandLineTools`, private cache `/private/tmp/adamas-v2-functions-draft/cache/canonical-functions`, and unset `LDFLAGS`/`CPPFLAGS`. Probe sources are retained at `/private/tmp/adamas-v2-functions-draft/probe`; logs are retained under its `canonical` subdirectory. The command form was:

```sh
env -u LDFLAGS -u CPPFLAGS "$PIN/.build/crystal" run "$PROBE_SOURCE" > "$LOG" 2>&1
```

The logs append the actual run exit status. Successful compilations emit a non-fatal linker warning that the pin's `.build/../lib/crystal` directory is absent; execution continues and the recorded status/output below are from the canonical binary. Runs were sequential, with no more than one compiler build at a time.

## Refreshed cases

All probe sources are in `/private/tmp/adamas-v2-functions-draft/probe/<name>.cr`; logs are in `/private/tmp/adamas-v2-functions-draft/probe/canonical/<name>.log`. Each row records full source and log SHA-256.

| Probe | Source SHA-256 | Canonical log SHA-256 | Result |
|---|---|---|---|
| `argument_local_effect` | `d30b72ecc9a8e33171122681ed21cd3d716e051df07d50c3b35b51c95499f330` | `fcae380492710325182ffb373f4864a071cb6f54533931d40cadc6920eaaee9a` | exit 0; prints `22`, distinguishing left-to-right argument evaluation through a grouped `if` assignment to a prebound local |
| `argument_mutation` | `e896b039c73a6704a7a3f34709fd681b7fc0af4e0035eb07af180d944941a718` | `2d70e1c1a0ee7b33fe4b59372a0fd0c1ddf614ba735542155548688ced8a5f91` | exit 0; prints `12`, `2` |
| `dead_branch_bool_mismatch` | `3597c8494eccf866eb77961a6a9971a99e206558213c1f1e63e1bca5b43352cd` | `3aabc6e647529850b66b2e3eafe23ea9a51d4ce10af14f50c3a050a89bfec24b` | exit 1; called `: Int32` body returns `Bool`, even under `if false` |
| `unused_bool_mismatch` | `bfb6a83ea925807a6d87e374033597864b183fce8fad44569832fb95538956d9` | `75f08355f952c3c22b9b528ee60f4e1086873ceb4dcff27a4368593494e96e2e` | exit 0; uncalled `: Int32` body returns `Bool` |
| `argument_order` | `d75c5fbf0a3794037132ce99da4de66a5b45c8bebd3821ee4bcf8ab30efe7be4` | `2644bbf6a7aa04aca8a4621f529c369f6d1003923fa6e528a5dcf52061559ce3` | exit 0; prints `1`, `2`, `12` |
| `ast_shape` | `a56c503393f4f3e02f70860df1b9981d0fbbb3ab81d5ab5d53a639a369eadf75` | `680989763b7d4bc8637e0914f1ef76272ccf9abd118644f30af0eb60a2fa3f79` | exit 0; AST includes top-level `Expressions[Def, Call]` |
| `basic` | `cf6c0d68a8f842ef22ef538d98edcd75ae55673be3061ea0eb7e7e5916db9bce` | `3cdd7772239f183104b975253e2b8b8fbc2bfb9b1762f82b6c9f99dd5971a1c8` | exit 0; prints `42`, `true`, `2` |
| `dead_branch_invalid_body` | `f07ee132125938f1a382c17c39a2c6b62c2a7b625185fcfbf285a15404e3d842` | `f6edbaa2d6c43074b2de51c608d33774e5d411ab9ec706e8be511b67ef4381e4` | exit 1; called method under `if false` fails declared `Int32` return check |
| `forward_recursive` | `96de8ab57b52096d94a3e53bb4b3df0a2aa9f70c52f2912e689e0ef918366955` | `d584de940282790f4d6c9b83bcfaf5ba82286b38d6afd08b2bf94223cf46cd21` | exit 0; forward mutual recursion prints `true` |
| `nested_overflow` | `5681cb09e785e4f522e4889812b9853f081ab2c1e9eef70b79942d19c51ed897` | `8ceab11cfdc41396290cc9e6c58fc1b1b89d7a687496b47a8f8fcd60802f51ec` | exit 1; nested helper chain raises overflow |
| `no_capture` | `92d9edd93cd50df63fe9e19082687d5662ab2a38f641ef5d3f33316d1d9a7d2e` | `0ccb3ff66909e0609feea4f6433392829b55122a91f8c23c98f466406a236658` | exit 1; top-level name is undefined inside method |
| `no_param_leak` | `0b002c4cd55100acad1ee0ab6ae42e98e6a09e1fa6d4f7071bb78a681423fc7b` | `d778c7d7a9ddc5716401b0f82f262fcb6961f4e90e122ff8894c27a1f545b907` | exit 1; parameter is undefined at top level |
| `overloaded_names` | `211e53db14c29b5917bb0832486269d4ad6d68e10c5f62783e43ee7a6f2c38c0` | `e058a2cab01ae34bcb133e1035bb8c6c3047839fc561f3067cc2348a468f4fa3` | exit 0; selected `Int32` overload prints `1` |
| `parameter_scope` | `61269040d3aab53916224ec939587c55669eff762b40f42ab45bc2d5dee7d31b` | `a7a5068e10a2c802d98f99f4bfb91e3701c56fdf51a05553bdd50200cf3a5167` | exit 0; prints `3`, `9` |
| `same_name_call` | `e28cb86d5c677a9bce7889fcf97b4f606b2dc8200028c70a78e980fcf0ce25e3` | `75830b6426ab46c41685fc682c96b6d78786f51ffa9287e381a381c5ea2a679b` | exit 0; parenthesized calls despite same-named local/parameter print `3`, `3` |
| `top_level_def_capture` | `91e2ca758b56db2690681d1df5d6cbab94533ff3300d05392688e7a85d85f988` | `c7baa87af13468f99dfd98f66af88342fb076b4386e8452f15ac1e1ee2f00ae3` | exit 0; fixture wrapper captures main and prints `VALUE 5` |
| `top_level_def_position` | `b519a42a3f9346aeb7f0bd25c2a697e4acea4486bf1afa29570a5b445c8877fa` | `a075242683254a3ede66219f825bd35f150005c505264b28addc2420ecebe339` | exit 0; parser AST shows `Def` within `Expressions` before and after a main expression, and a `Def` root for declarations only |
| `unused_invalid` | `6eddc20ff4f9ea4d81102eb66d394f54e373c86f6db6dee8cdaef3abfd8ff356` | `157f1c48d5f121fc7fb7646e586ddf9c065a1ebd1fedd6eb8a3370b1bd6118cf` | exit 0; uncalled invalid definition, main prints `7` |
| `unused_unknown` | `c18d7a4e2977f9eb95cbeebeb555676c34b19ebede1f4b847e9ac85f16d05587` | `157f1c48d5f121fc7fb7646e586ddf9c065a1ebd1fedd6eb8a3370b1bd6118cf` | exit 0; uncalled unknown call, main prints `7` |
| `unused_unknown_type` | `b577d436cf378ef6b31f5450ba6c517e6be302fc96390e31e665e85883010d23` | `157f1c48d5f121fc7fb7646e586ddf9c065a1ebd1fedd6eb8a3370b1bd6118cf` | exit 0; uncalled unknown type, main prints `7` |
| `used_invalid` | `1a2203923a1371f0943d399055275e5d9307e6d8c59ff3eec9cd003f4882747f` | `4869f8d10cfc4291dcfb06d461738bd9a35b7dac21c00d06cf267adaa6b4ddcc` | exit 1; reached method fails declared `Int32` return check |
| `wrong_arg_type` | `172c2c50109b7d90a6d5acbdb79ced36cdfb017796a71c239fb84fb38331afab` | `42b14a8dd299bb6dedb1ec9998cb9bfaa7a757b91f4a819fd24f2bf2ad94cabf` | exit 1; `Bool` passed where `Int32` is required |
| `wrapped_def` | `44c5fcccfbdeb604d238806b5943a3a5ced50a0b8dd4c6222f1d825318de06d8` | `d8d07e3ebb64e5efe7a7122575fec0cd9be76f4f283ea5c340020990a04659e9` | exit 1; a declaration nested in `begin` fails with `can't declare def dynamically` |
| `zero_arity` | `4b7c017c4af78c1946d07705892089e8350f86ddfb0fa1396d12931086f6bf1b` | `157f1c48d5f121fc7fb7646e586ddf9c065a1ebd1fedd6eb8a3370b1bd6118cf` | exit 0; `f()` zero-arity call prints `7` |

## Historical and unverified logs

The earlier `/private/tmp/adamas-v2-functions-draft/probe/current/argument_local_effect.log` is preserved but is **not canonical**: it was run with `/private/tmp/adamas-v2-oracle.420l7W/source/.build/crystal`, binary SHA-256 `e7c14dc0cc87f0022524be1c4d3636ca37a1d608ba2e49645df71e829065488e`, and has log SHA-256 `1ba90e2d96f64b0697712a319a6eed785d4394480b705eccaa29cecc148201fa`. Other pre-index `/private/tmp/adamas-v2-functions-draft/probe/current/*.log` files do not retain a binary path/hash alongside the invocation, so they are unverified and are not used as canonical evidence. The refreshed `probe/canonical/*.log` set supersedes them for these cases.

Root independently reran the same local-effect source with canonical S0 and reported exit 0/output `22`; retained log: `/private/tmp/adamas-v2-root-chain-checks.TCLct9/function-argument-effect-pin.log`, SHA-256 `5fa93e269e79e28a10dbaad8765af9def54d65334325a4f72fe53abfb7e5310d`. The retained copy `/private/tmp/adamas-v2-functions-draft/probe/current/argument_local_effect.canonical.log` has that same hash and is identified from the root-run record, not from its filename.

Refresh this index if any probe source, oracle manifest/archive, canonical binary, source pin, or invocation environment changes. The parser RED test is a candidate behavior test, not a pinned oracle probe, and is outside this index. Refresh this index if a probe source, pin, binary, or invocation environment changes.
