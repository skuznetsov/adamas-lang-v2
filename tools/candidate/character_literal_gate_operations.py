"""Fixed operation table for owner_static_method_gate.py; no subprocess loop."""
from __future__ import annotations

import hashlib
import importlib.util
import sys
import sysconfig
from pathlib import Path

_CURRENT_V4_OPERATIONS_PATH = Path(__file__).resolve().with_name("current_v4_candidate_operations.py")
_CURRENT_V4_OPERATIONS_SPEC = importlib.util.spec_from_file_location(
    "owner_static_current_v4_candidate_operations", _CURRENT_V4_OPERATIONS_PATH
)
if _CURRENT_V4_OPERATIONS_SPEC is None or _CURRENT_V4_OPERATIONS_SPEC.loader is None:
    raise RuntimeError(f"cannot load fixed current-v4 operations: {_CURRENT_V4_OPERATIONS_PATH}")
current_v4_operations = importlib.util.module_from_spec(_CURRENT_V4_OPERATIONS_SPEC)
sys.modules[_CURRENT_V4_OPERATIONS_SPEC.name] = current_v4_operations
_CURRENT_V4_OPERATIONS_SPEC.loader.exec_module(current_v4_operations)

# The gate imports this module after B's handback and remains the sole supervisor.
PINNED_PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
PYTHON = Path(sys.executable).resolve()
SOURCE = "spec/frontend/fixtures/parser_source_span_full_file/character_probe.cr"
FIXTURE = "spec/frontend/fixtures/parser_source_span_full_file/character_probe.json"
CAPTURE_RUN_ROOT = ".cache/oracle/verification/multiline-call/source-span-full-file-pin/runs"
PIN_PREFIX = "source-span-full-file-pin"
CANDIDATE = "tools/candidate/source_span_candidate_wire.cr"
CRYSTAL_RELATIVE = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/.build/crystal"
ORACLE_BUILD = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/oracle-build.json"
ORACLE_ARCHIVE = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source-archive.tar.gz"
PIN_SOURCE_ROOT = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
RAW_CHAR_CHECK = "spec/frontend/check_source_span_raw_char_literal_projection.py"
METHOD_KEYWORD_SEPARATOR_CHECK = "spec/frontend/check_source_span_method_keyword_separator_projection.py"
METHOD_KEYWORD_SEPARATOR_SOURCES = {
    "method-keyword-separator-pin-capture-ordinary": "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_ordinary.cr",
    "method-keyword-separator-pin-capture-typed-ivar": "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_typed_ivar.cr",
}
METHOD_KEYWORD_SEPARATOR_FIXTURES = {
    "method-keyword-separator-pin-capture-ordinary": "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_ordinary.json",
    "method-keyword-separator-pin-capture-typed-ivar": "spec/frontend/fixtures/parser_source_span_full_file/method_keyword_separator_typed_ivar.json",
}
METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES = {
    "method-keyword-separator-compare-ordinary": METHOD_KEYWORD_SEPARATOR_FIXTURES[
        "method-keyword-separator-pin-capture-ordinary"
    ],
    "method-keyword-separator-compare-typed-ivar": METHOD_KEYWORD_SEPARATOR_FIXTURES[
        "method-keyword-separator-pin-capture-typed-ivar"
    ],
}
DIRECT_SELF_CASE_SOURCE = "spec/frontend/fixtures/parser_source_span_full_file/direct_self_case_probe.cr"
DIRECT_SELF_CASE_FIXTURE = "spec/frontend/fixtures/parser_source_span_full_file/direct_self_case_probe.json"
DIRECT_SELF_CASE_PIN_CAPTURE = "direct-self-case-pin-capture"
DIRECT_SELF_CASE_FULL_AST_COMPARE = "direct-self-case-full-ast-compare"
DIRECT_SELF_CASE_SOURCES = {DIRECT_SELF_CASE_PIN_CAPTURE: DIRECT_SELF_CASE_SOURCE}
DIRECT_SELF_CASE_FIXTURES = {DIRECT_SELF_CASE_PIN_CAPTURE: DIRECT_SELF_CASE_FIXTURE}
DIRECT_SELF_CASE_COMPARE_FIXTURES = {DIRECT_SELF_CASE_FULL_AST_COMPARE: DIRECT_SELF_CASE_FIXTURE}
PROC_LITERAL_SOURCE = "spec/frontend/fixtures/parser_source_span_full_file/proc_literal_probe.cr"
PROC_LITERAL_FIXTURE = "spec/frontend/fixtures/parser_source_span_full_file/proc_literal_probe.json"
PROC_LITERAL_PIN_CAPTURE = "proc-literal-pin-capture"
PROC_LITERAL_SOURCES = {PROC_LITERAL_PIN_CAPTURE: PROC_LITERAL_SOURCE}
PROC_LITERAL_FIXTURES = {PROC_LITERAL_PIN_CAPTURE: PROC_LITERAL_FIXTURE}
PROC_LITERAL_V4_SERIALIZER = "proc-literal-v4-serializer"
PROC_LITERAL_V4_WIRE_READER = "proc-literal-v4-wire-reader"
PROC_LITERAL_V4_SERIALIZER_SPEC = "spec/frontend/proc_literal_candidate_wire_spec.cr"
PROC_LITERAL_V4_WIRE_CHECKER = "spec/frontend/check_source_closure_candidate_tree_v4.py"
PROC_LITERAL_V4_SCHEMA = "tools/candidate/source_closure_candidate_schema_v4.json"
PROC_LITERAL_V3_SCHEMA = "tools/candidate/source_closure_candidate_schema_v3.json"
PROC_LITERAL_V4_SCHEMA_LOADER = "tools/candidate/source_closure_candidate_schema.py"
PROC_LITERAL_V4_WIRE_MODULE = "tools/candidate/source_closure_candidate_tree/wire.py"
PROC_LITERAL_V4_WIRE_HELPER = "tools/candidate/source_closure_candidate_tree/proc_literal_wire.py"
PROC_LITERAL_V4_SERIALIZER_LABEL = "owner-static-proc-literal-v4-serializer-20261009-01"
PROC_LITERAL_V4_ARTIFACT = Path(
    ".cache/oracle/verification/owner-static-method/test-gate/runs"
) / PROC_LITERAL_V4_SERIALIZER_LABEL / "tmp/proc-literal-wire.json"
GIT_LINK = Path("/opt/homebrew/bin/git")
GIT_TARGET = Path("/opt/homebrew/Cellar/git/2.55.0/bin/git")

# Each operation is a fixed one-child command. The raw-char guard path is
# intentionally mandatory; absent C-owned coverage makes its preflight fail.
OPERATIONS: dict[str, tuple[str, ...]] = {
    "character-pin-capture": (
        SOURCE,
        "tools/candidate/capture_source_span_fixture.py",
        "tools/oracle/source_span_full_ast.cr",
        "tools/candidate/compare_native_slice.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    "method-keyword-separator-pin-capture-ordinary": (
        METHOD_KEYWORD_SEPARATOR_SOURCES["method-keyword-separator-pin-capture-ordinary"],
        "tools/candidate/capture_source_span_fixture.py",
        "tools/oracle/source_span_full_ast.cr",
        "tools/candidate/compare_native_slice.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    "method-keyword-separator-pin-capture-typed-ivar": (
        METHOD_KEYWORD_SEPARATOR_SOURCES["method-keyword-separator-pin-capture-typed-ivar"],
        "tools/candidate/capture_source_span_fixture.py",
        "tools/oracle/source_span_full_ast.cr",
        "tools/candidate/compare_native_slice.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    DIRECT_SELF_CASE_PIN_CAPTURE: (
        DIRECT_SELF_CASE_SOURCE,
        "tools/candidate/capture_source_span_fixture.py",
        "tools/oracle/source_span_full_ast.cr",
        "tools/candidate/compare_native_slice.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    PROC_LITERAL_PIN_CAPTURE: (
        PROC_LITERAL_SOURCE,
        "tools/candidate/capture_source_span_fixture.py",
        "tools/oracle/source_span_full_ast.cr",
        "tools/candidate/compare_native_slice.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    PROC_LITERAL_V4_SERIALIZER: (
        PROC_LITERAL_V4_SERIALIZER_SPEC,
        PROC_LITERAL_SOURCE,
        "tools/candidate/source_closure_candidate_tree/model.cr",
        "tools/candidate/source_closure_candidate_tree/member_serializer.cr",
        "tools/candidate/source_closure_candidate_tree/secure_io.cr",
        PROC_LITERAL_V4_SCHEMA,
    ),
    PROC_LITERAL_V4_WIRE_READER: (
        PROC_LITERAL_V4_WIRE_CHECKER,
        PROC_LITERAL_SOURCE,
        PROC_LITERAL_V4_SCHEMA,
        PROC_LITERAL_V3_SCHEMA,
        PROC_LITERAL_V4_SCHEMA_LOADER,
        PROC_LITERAL_V4_WIRE_MODULE,
        PROC_LITERAL_V4_WIRE_HELPER,
    ),
    DIRECT_SELF_CASE_FULL_AST_COMPARE: (
        DIRECT_SELF_CASE_SOURCE,
        DIRECT_SELF_CASE_FIXTURE,
        "tools/candidate/compare_parser_slice.py",
        "tools/candidate/compare_native_slice.py",
        "tools/candidate/source_span_pin_normalizer.py",
        "tools/candidate/source_span_case_projection.py",
        CANDIDATE,
        "tools/oracle/source_span_full_ast.cr",
        "scripts/prepare_oracle.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    "character-current-v3-guard": (
        "spec/frontend/check_source_closure_candidate_tree.py",
        "tools/candidate/source_closure_candidate_schema.py",
        "tools/candidate/source_closure_candidate_schema_v3.json",
        "tools/candidate/source_closure_candidate_tree/wire.py",
        "tools/candidate/source_closure_candidate_tree/prepare_verified_view.py",
        "tools/candidate/source_closure_manifest.py",
    ),
    "candidate-v4-view": (
        "tools/candidate/source_closure_candidate_tree/prepare_verified_view.py",
    ),
    "candidate-v4-full-capture": (
        "tools/candidate/source_closure_candidate_tree.cr",
    ),
    "candidate-v4-run-replay": (
        "tools/candidate/check_source_closure_candidate_run_v4.py",
    ),
    "character-capture-contract-guard": (
        "spec/frontend/check_source_span_full_ast_capture_contract.py",
        "tools/candidate/capture_source_span_fixture.py",
        "tools/candidate/compare_native_slice.py",
        SOURCE,
        FIXTURE,
    ),
    "character-raw-char-guard": (
        RAW_CHAR_CHECK,
        "tools/candidate/source_span_raw_char_literal_projection.py",
        "tools/candidate/source_span_method_keyword_separator_projection.py",
        "tools/candidate/source_span_pin_normalizer.py",
        SOURCE,
        FIXTURE,
    ),
    "character-method-keyword-separator-guard": (
        METHOD_KEYWORD_SEPARATOR_CHECK,
        "tools/candidate/source_span_method_keyword_separator_projection.py",
        "tools/candidate/source_span_pin_normalizer.py",
        METHOD_KEYWORD_SEPARATOR_FIXTURES["method-keyword-separator-pin-capture-ordinary"],
        METHOD_KEYWORD_SEPARATOR_FIXTURES["method-keyword-separator-pin-capture-typed-ivar"],
    ),
    "character-full-ast-compare": (
        FIXTURE,
        "tools/candidate/compare_parser_slice.py",
        "tools/candidate/compare_native_slice.py",
        "tools/candidate/source_span_pin_normalizer.py",
        "tools/candidate/source_span_raw_char_literal_projection.py",
        "tools/candidate/source_span_method_keyword_separator_projection.py",
        CANDIDATE,
        "tools/oracle/source_span_full_ast.cr",
        "scripts/prepare_oracle.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    "method-keyword-separator-compare-ordinary": (
        METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES["method-keyword-separator-compare-ordinary"],
        "tools/candidate/compare_parser_slice.py",
        "tools/candidate/compare_native_slice.py",
        "tools/candidate/source_span_pin_normalizer.py",
        "tools/candidate/source_span_method_keyword_separator_projection.py",
        CANDIDATE,
        "tools/oracle/source_span_full_ast.cr",
        "scripts/prepare_oracle.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
    "method-keyword-separator-compare-typed-ivar": (
        METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES["method-keyword-separator-compare-typed-ivar"],
        "tools/candidate/compare_parser_slice.py",
        "tools/candidate/compare_native_slice.py",
        "tools/candidate/source_span_pin_normalizer.py",
        "tools/candidate/source_span_method_keyword_separator_projection.py",
        CANDIDATE,
        "tools/oracle/source_span_full_ast.cr",
        "scripts/prepare_oracle.py",
        "tools/oracle/oracle-manifest.json",
        ORACLE_BUILD,
        "tools/native/toolchain-manifest.json",
    ),
}


def selected_paths(operation: str) -> tuple[str, ...]:
    try:
        return OPERATIONS[operation]
    except KeyError as exc:
        raise ValueError(f"unknown fixed character operation: {operation}") from exc


def _date_and_sequence(gate_label: str, operation: str) -> tuple[str, str]:
    prefix = f"owner-static-{operation}-"
    if not gate_label.startswith(prefix):
        raise ValueError("gate label does not match the fixed operation")
    parts = gate_label[len(prefix):].split("-")
    if len(parts) != 2 or len(parts[0]) != 8 or len(parts[1]) != 2 or not all(p.isdigit() for p in parts):
        raise ValueError("gate label must end YYYYMMDD-NN")
    return parts[0], parts[1]


def command(operation: str, gate_label: str, gate_run_dir: Path, repo: Path) -> list[str]:
    """Return only the reviewed argv for a named operation."""
    if operation in current_v4_operations.MODES:
        return current_v4_operations.command(operation, gate_label, gate_run_dir, repo)
    date, sequence = _date_and_sequence(gate_label, operation)
    py = [str(PYTHON), "-I", "-B", "-S"]
    if operation == "character-pin-capture":
        return py + [
            "tools/candidate/capture_source_span_fixture.py",
            "--label", f"{PIN_PREFIX}-{date}-{sequence}",
            "--source", SOURCE,
            "--fixture", FIXTURE,
            "--root-kind", "Crystal::ClassDef",
            "--pin-child-timeout-seconds", "90",
        ]
    if operation in METHOD_KEYWORD_SEPARATOR_SOURCES:
        return py + [
            "tools/candidate/capture_source_span_fixture.py",
            "--label", f"{PIN_PREFIX}-{date}-{sequence}",
            "--source", METHOD_KEYWORD_SEPARATOR_SOURCES[operation],
            "--fixture", METHOD_KEYWORD_SEPARATOR_FIXTURES[operation],
            "--root-kind", "Crystal::ClassDef",
            "--pin-child-timeout-seconds", "90",
        ]
    if operation in DIRECT_SELF_CASE_SOURCES:
        return py + [
            "tools/candidate/capture_source_span_fixture.py",
            "--label", f"{PIN_PREFIX}-{date}-{sequence}",
            "--source", DIRECT_SELF_CASE_SOURCES[operation],
            "--fixture", DIRECT_SELF_CASE_FIXTURES[operation],
            "--root-kind", "Crystal::ClassDef",
            "--pin-child-timeout-seconds", "90",
        ]
    if operation in PROC_LITERAL_SOURCES:
        return py + [
            "tools/candidate/capture_source_span_fixture.py",
            "--label", f"{PIN_PREFIX}-{date}-{sequence}",
            "--source", PROC_LITERAL_SOURCES[operation],
            "--fixture", PROC_LITERAL_FIXTURES[operation],
            "--root-kind", "Crystal::ModuleDef",
            "--pin-child-timeout-seconds", "90",
        ]
    if operation == PROC_LITERAL_V4_SERIALIZER:
        return [str(repo / CRYSTAL_RELATIVE), "spec", PROC_LITERAL_V4_SERIALIZER_SPEC]
    if operation == PROC_LITERAL_V4_WIRE_READER:
        artifact = (repo / PROC_LITERAL_V4_ARTIFACT).relative_to(repo).as_posix()
        return py + [
            PROC_LITERAL_V4_WIRE_CHECKER,
            "--artifact", artifact,
            "--source", PROC_LITERAL_SOURCE,
        ]
    if operation == "character-current-v3-guard":
        return py + ["spec/frontend/check_source_closure_candidate_tree.py"]
    if operation == "character-capture-contract-guard":
        return py + ["spec/frontend/check_source_span_full_ast_capture_contract.py"]
    if operation == "character-raw-char-guard":
        return py + [RAW_CHAR_CHECK]
    if operation == "character-method-keyword-separator-guard":
        return py + [METHOD_KEYWORD_SEPARATOR_CHECK]
    if operation == "character-full-ast-compare":
        wire = gate_run_dir / "candidate-wire.json"
        wire_relative = wire.relative_to(repo).as_posix()
        return py + [
            "tools/candidate/compare_parser_slice.py",
            "--fixture", FIXTURE,
            "--candidate", CANDIDATE,
            "--crystal", CRYSTAL_RELATIVE,
            "--profile", "source-span",
            "--source-span-def-schema", "call-block-full-ast-v1",
            "--source-span-ast-schema", "generic-types-v2",
            "--source-span-char-literal-schema", "raw-char-literal-v1",
            "--source-span-candidate-wire-output", wire_relative,
        ]
    if operation in METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES:
        fixture = METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES[operation]
        wire_relative = (gate_run_dir / "candidate-wire.json").relative_to(repo).as_posix()
        argv = py + [
            "tools/candidate/compare_parser_slice.py",
            "--fixture", fixture,
            "--candidate", CANDIDATE,
            "--crystal", CRYSTAL_RELATIVE,
            "--profile", "source-span",
            "--source-span-def-schema", "call-block-full-ast-v1",
            "--source-span-ast-schema", "generic-types-v2",
            "--source-span-method-keyword-separator-schema", "method-keyword-separator-v1",
        ]
        argv.extend(("--source-span-candidate-wire-output", wire_relative))
        return argv
    if operation in DIRECT_SELF_CASE_COMPARE_FIXTURES:
        fixture = DIRECT_SELF_CASE_COMPARE_FIXTURES[operation]
        wire_relative = (gate_run_dir / "candidate-wire.json").relative_to(repo).as_posix()
        return py + [
            "tools/candidate/compare_parser_slice.py",
            "--fixture", fixture,
            "--candidate", CANDIDATE,
            "--crystal", CRYSTAL_RELATIVE,
            "--profile", "source-span",
            "--source-span-def-schema", "call-block-full-ast-v1",
            "--source-span-ast-schema", "call-block-full-ast-v1",
            "--source-span-case-schema", "case-when-full-ast-v1",
            "--source-span-candidate-wire-output", wire_relative,
        ]
    raise ValueError(f"unknown fixed character operation: {operation}")


def extra_inputs(operation: str, repo: Path, *, gate_label: str | None = None) -> tuple[Path, ...]:
    """Inputs outside the gate's existing src/spec/Pin-src/toolchain closure."""
    if operation in current_v4_operations.MODES:
        if gate_label is None:
            raise ValueError("current-v4 operation input closure requires its fixed gate label")
        paths = set(python_runtime_inputs())
        paths.add(Path(__file__).resolve())
        paths.add(Path(current_v4_operations.__file__).resolve())
        paths.update(current_v4_operations.extra_inputs(operation, gate_label, repo))
        return tuple(sorted(paths, key=str))
    if operation not in OPERATIONS:
        raise ValueError(f"unknown fixed character operation: {operation}")
    paths = set(python_runtime_inputs())
    paths.add(Path(__file__).resolve())

    # Freeze the direct and dynamic local imports of the selected operation.
    # The raw-char guard is intentionally listed even before C installs it, so
    # preflight fails closed on the absent selected path.
    for relative in OPERATIONS[operation]:
        paths.add(_regular_file(repo / relative))
    if operation == PROC_LITERAL_V4_WIRE_READER:
        # This reader is a separate fixed operation. Bind the exact artifact
        # emitted by the preceding serializer operation as an input; synthetic
        # capture identity fields remain structural test data, not a verified
        # source-closure view or membership claim.
        paths.add(_regular_file(repo / PROC_LITERAL_V4_ARTIFACT))
    tree_root = repo / "tools/candidate/source_closure_candidate_tree"
    if operation == "character-current-v3-guard":
        paths.update(_python_files(tree_root))

    if operation in {
        "character-full-ast-compare",
        *METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES,
        *DIRECT_SELF_CASE_COMPARE_FIXTURES,
    }:
        # compare_parser_slice.py invokes prepare_oracle.py --verify. The gate
        # already binds the manifests, compiler, source/src .cr/.json files,
        # and toolchain; bind this helper's archive, ignore rule, and resolved
        # git executable explicitly as well.
        paths.add(_regular_file(repo / ".gitignore"))
        paths.add(_regular_file(repo / ORACLE_ARCHIVE))
        if GIT_LINK.resolve(strict=True) != GIT_TARGET:
            raise FileNotFoundError("fixed PATH git link no longer resolves to the reviewed Homebrew executable")
        paths.add(_regular_file(GIT_TARGET))
        # prepare_oracle.source_digest hashes every regular source-archive file
        # except the two explicitly excluded roots. Symlink target text is
        # checked independently by the root before and after comparison.
        paths.update(_pinned_source_regular_files(repo / PIN_SOURCE_ROOT))

    pin_root = repo / PIN_SOURCE_ROOT
    if operation in {
        "character-pin-capture",
        "character-full-ast-compare",
        *METHOD_KEYWORD_SEPARATOR_SOURCES,
        *METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES,
        *DIRECT_SELF_CASE_SOURCES,
        *DIRECT_SELF_CASE_COMPARE_FIXTURES,
        *PROC_LITERAL_SOURCES,
    }:
        lib = pin_root / "lib"
        if not lib.is_dir():
            raise FileNotFoundError(f"pinned stdlib tree is missing or symlinked: {lib}")
        pending = [lib.resolve(strict=True)]
        visited: set[Path] = set()
        pin_root_resolved = pin_root.resolve(strict=True)
        while pending:
            directory = pending.pop().resolve(strict=True)
            if directory in visited:
                continue
            if not directory.is_relative_to(pin_root_resolved):
                raise FileNotFoundError(f"pinned Crystal stdlib link escapes its source tree: {directory}")
            visited.add(directory)
            for path in sorted(directory.iterdir(), key=str):
                resolved = path.resolve(strict=True) if path.is_symlink() else path
                if not resolved.is_relative_to(pin_root_resolved):
                    raise FileNotFoundError(f"pinned Crystal stdlib link escapes its source tree: {path}")
                if resolved.is_dir():
                    pending.append(resolved)
                elif resolved.is_file() and resolved.suffix == ".cr":
                    paths.add(_regular_file(resolved))
    return tuple(sorted(paths, key=str))


def _regular_file(path: Path) -> Path:
    """Return a stable absolute regular-file input, refusing symlinks."""
    if path.is_symlink() or not path.is_file():
        raise FileNotFoundError(f"required input is not a regular nonsymlink file: {path}")
    return path.resolve(strict=True)


def _pinned_source_regular_files(root: Path) -> set[Path]:
    """Bind all regular files consumed by prepare_oracle.source_digest."""
    if root.is_symlink() or not root.is_dir():
        raise FileNotFoundError(f"pinned source tree is missing or symlinked: {root}")
    result: set[Path] = set()
    for path in root.rglob("*"):
        relative = path.relative_to(root)
        if relative.parts and relative.parts[0] in {".build", "seed-cache"}:
            continue
        if path.is_symlink() or path.is_dir():
            continue
        if path.is_file():
            result.add(_regular_file(path))
    return result


def _excluded_runtime_path(path: Path) -> bool:
    return any(part in {"site-packages", "dist-packages"} for part in path.parts)


def _python_files(root: Path) -> set[Path]:
    """Bind importable Python source/bytecode under one active runtime root."""
    if root.is_symlink() or not root.is_dir():
        raise FileNotFoundError(f"Python runtime directory is missing or symlinked: {root}")
    result: set[Path] = set()
    for path in root.rglob("*"):
        if _excluded_runtime_path(path):
            continue
        if path.is_symlink():
            raise FileNotFoundError(f"Python runtime input is a symlink: {path}")
        if path.is_file() and path.suffix in {".py", ".pyc"}:
            result.add(_regular_file(path))
    return result


def python_runtime_inputs() -> tuple[Path, ...]:
    """Bind the isolated interpreter, active stdlib, native modules and config."""
    if not PINNED_PYTHON.is_file() or PYTHON != PINNED_PYTHON.resolve(strict=True):
        raise FileNotFoundError(f"gate interpreter is not the pinned Python 3.12: {PYTHON}")
    paths: set[Path] = {_regular_file(PYTHON)}
    config_paths = sysconfig.get_paths()
    roots: set[Path] = set()
    for key in ("stdlib", "platstdlib"):
        value = config_paths.get(key)
        if isinstance(value, str) and value:
            root = Path(value)
            if not _excluded_runtime_path(root):
                roots.add(root)
    for root in roots:
        paths.update(_python_files(root))

    shared = sysconfig.get_config_var("DESTSHARED")
    if not isinstance(shared, str) or not shared:
        raise FileNotFoundError("Python runtime does not expose its lib-dynload directory")
    shared_root = Path(shared)
    if shared_root.is_symlink() or not shared_root.is_dir():
        raise FileNotFoundError(f"Python lib-dynload directory is missing or symlinked: {shared_root}")
    for path in shared_root.iterdir():
        if path.is_symlink():
            raise FileNotFoundError(f"Python native module is a symlink: {path}")
        if path.is_file():
            paths.add(_regular_file(path))

    # Preserve actual runtime zip entries, and interpreter config/library
    # files when this Python build exposes them as active dependencies.
    for raw in sys.path:
        if not raw:
            continue
        candidate = Path(raw)
        if not candidate.is_absolute():
            continue
        if candidate.suffix == ".zip" and candidate.exists():
            paths.add(_regular_file(candidate))
        elif candidate.is_dir() and not _excluded_runtime_path(candidate):
            paths.update(_python_files(candidate))
    makefile = sysconfig.get_makefile_filename()
    config_h = sysconfig.get_config_h_filename()
    for value in (makefile, config_h):
        if value:
            candidate = Path(value)
            if candidate.exists():
                paths.add(_regular_file(candidate))
    library_dir = sysconfig.get_config_var("LIBDIR")
    library_name = sysconfig.get_config_var("LDLIBRARY")
    if isinstance(library_dir, str) and isinstance(library_name, str) and library_dir and library_name:
        library = Path(library_dir) / library_name
        if library.exists():
            paths.add(_regular_file(library))
    return tuple(sorted(paths, key=str))


def expected_outputs(operation: str, gate_label: str, gate_run_dir: Path, repo: Path) -> tuple[Path, ...]:
    if operation in current_v4_operations.MODES:
        return tuple(current_v4_operations.expected_outputs(operation, gate_label, gate_run_dir, repo))
    date, sequence = _date_and_sequence(gate_label, operation)
    if operation == "character-pin-capture":
        return (
            repo / CAPTURE_RUN_ROOT / f"{PIN_PREFIX}-{date}-{sequence}",
            repo / FIXTURE,
        )
    if operation in METHOD_KEYWORD_SEPARATOR_SOURCES:
        return (
            repo / CAPTURE_RUN_ROOT / f"{PIN_PREFIX}-{date}-{sequence}",
            repo / METHOD_KEYWORD_SEPARATOR_FIXTURES[operation],
        )
    if operation in DIRECT_SELF_CASE_SOURCES:
        return (
            repo / CAPTURE_RUN_ROOT / f"{PIN_PREFIX}-{date}-{sequence}",
            repo / DIRECT_SELF_CASE_FIXTURES[operation],
        )
    if operation in PROC_LITERAL_SOURCES:
        return (
            repo / CAPTURE_RUN_ROOT / f"{PIN_PREFIX}-{date}-{sequence}",
            repo / PROC_LITERAL_FIXTURES[operation],
        )
    if operation == PROC_LITERAL_V4_SERIALIZER:
        return (gate_run_dir / "tmp" / "proc-literal-wire.json",)
    if operation in {
        "character-full-ast-compare",
        *METHOD_KEYWORD_SEPARATOR_COMPARE_FIXTURES,
        *DIRECT_SELF_CASE_COMPARE_FIXTURES,
    }:
        return (gate_run_dir / "candidate-wire.json",)
    return ()


def assert_outputs_absent(operation: str, gate_label: str, gate_run_dir: Path, repo: Path) -> None:
    for path in expected_outputs(operation, gate_label, gate_run_dir, repo):
        if path.exists() or path.is_symlink():
            raise FileExistsError(f"fixed operation output already exists: {path}")


def output_rows(operation: str, gate_label: str, gate_run_dir: Path, repo: Path) -> list[dict[str, object]]:
    """Hash produced files beneath fixed outputs for the existing gate record."""
    if operation in current_v4_operations.MODES:
        return list(current_v4_operations.output_rows(operation, gate_label, gate_run_dir, repo))
    rows: list[dict[str, object]] = []
    for target in expected_outputs(operation, gate_label, gate_run_dir, repo):
        if target.is_symlink():
            raise OSError(f"operation output is a symlink: {target}")
        if not target.exists():
            rows.append({"path": target.relative_to(repo).as_posix(), "present": False})
            continue
        if target.is_file():
            candidates = (target,)
        elif target.is_dir():
            candidates = tuple(sorted(target.rglob("*"), key=str))
        else:
            raise OSError(f"operation output is not a regular file or directory: {target}")
        rows.append({"path": target.relative_to(repo).as_posix(), "present": True, "kind": "directory" if target.is_dir() else "file"})
        for candidate in candidates:
            if candidate.is_symlink():
                raise OSError(f"operation output contains a symlink: {candidate}")
            if candidate.is_dir():
                continue
            if not candidate.is_file():
                raise OSError(f"operation output contains a non-file entry: {candidate}")
            value = candidate.read_bytes()
            rows.append({
                "path": candidate.relative_to(repo).as_posix(),
                "present": True,
                "bytes": len(value),
                "sha256": hashlib.sha256(value).hexdigest(),
            })
    return rows
