#!/opt/homebrew/Caskroom/miniconda/base/bin/python3.12
"""Run the frozen current-v4 static-profile capacity integration matrix.

The proof fixture starts from the authenticated 127-member closure recorded at
``9e62e68c7b84eb6f061437a98402455b2c4e6408``. Its source bytes are read from
the repository's historical Git tree at ``1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd``;
current production tooling is copied from the invoking checkout. When invoked
at that exact source baseline, the checker also confirms the live checkout is
the same 127-member closure. Later source growth does not change this pinned
historical fixture or make the checker require the live checkout to remain at
127 members.

The checker binds all schema-bound source and production-tool inputs at the
invoking snapshot. It is a state-bound capacity proof, not a future parser
regression checker; changes to those inputs require a fresh run.

This exercises manifest verification, view preparation, Python and Crystal
profile admission, full CaptureRunner publication, and strict replay. It does
not establish parser acceptance, AST parity, typechecking, runtime support, or
S1/bootstrap completion.
"""
from __future__ import annotations

import ast
import copy
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import types
from typing import Any


REPO = Path(__file__).resolve().parents[2]
TEMPLATE = Path(
    "/private/tmp/adamas-v2-current-v4-source-census-9e62e68c7b84eb6f061437a98402455b2c4e6408-01/static-local-manifest.json"
)
TEMPLATE_SHA256 = "ed2e84b477c090854f8924b775e01237c698edd5f71458ed5b45554180fba234"
BASELINE_SOURCE_HEAD = "1ff9a4804d0d430e7e1f1cc3ae2b7afb2c6464dd"
TEMPLATE_SOURCE_HEAD = "9e62e68c7b84eb6f061437a98402455b2c4e6408"
UNBOUND_HOST = "src/adamas_v2/compiler/frontend_single_unit_parser_port.cr"
V1 = "adamas-v2-static-literal-local-require-closure/v1"
V2 = "adamas-v2-static-literal-local-require-closure/v2"
PYTHON = Path("/opt/homebrew/Caskroom/miniconda/base/bin/python3.12")
GIT = Path("/usr/bin/git")
PIN_REL = ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source/src"
PIN_COMMIT = "73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef"
PIN_TREE = "730a7bb495489de56f9d9681e2f6fbcf86d64794"
PIN_VERSION = "1.21.1"
PIN_SOURCE = REPO / ".cache/oracle/crystal-73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef/source"
PIN_CRYSTAL = PIN_SOURCE / ".build/crystal"
PIN_CRYSTAL_SHA256 = "a8dcc320d058107ee84f8504ce42d87d929e2a31ec7f7e41a08992079aaf4fe6"
SCANNER_REL = "tools/candidate/compare_source_closure.py"
ORACLE_REL = "tools/oracle/oracle-manifest.json"
SCHEMA_LOADER_REL = "tools/candidate/source_closure_candidate_schema.py"
SCHEMA_MAP_REL = "tools/candidate/source_closure_candidate_schema_v4.json"
WIRE_REL = "tools/candidate/source_closure_candidate_tree/wire.py"
PREPARE_REL = "tools/candidate/source_closure_candidate_tree/prepare_verified_view.py"
CRYSTAL_CLI_REL = "tools/candidate/source_closure_candidate_tree.cr"
UNBOUND_DIR = "src/adamas_v2/capacity_profile_v2"

MANIFEST_RELS = (
    "tools/candidate/_source_closure_manifest_types.py",
    "tools/candidate/_source_closure_manifest_io.py",
    "tools/candidate/_source_closure_manifest_metadata.py",
    "tools/candidate/_source_closure_manifest_graph.py",
    "tools/candidate/source_closure_manifest.py",
)
TREE_RELS = (
    PREPARE_REL,
    CRYSTAL_CLI_REL,
    "tools/candidate/source_closure_candidate_tree/model.cr",
    "tools/candidate/source_closure_candidate_tree/secure_io.cr",
    "tools/candidate/source_closure_candidate_tree/member_serializer.cr",
    "tools/candidate/source_closure_candidate_tree/capture_runner.cr",
    WIRE_REL,
    "tools/candidate/source_closure_candidate_tree/proc_literal_wire.py",
)
SCHEMA_MAP_RELS = tuple(
    f"tools/candidate/source_closure_candidate_schema_v{version}.json"
    for version in (1, 2, 3, 4)
)
TOOL_RELS = (
    *MANIFEST_RELS,
    SCANNER_REL,
    ORACLE_REL,
    "tools/candidate/current_v4_census_validation.py",
    "tools/candidate/current_v4_candidate_operations.py",
    SCHEMA_LOADER_REL,
    *SCHEMA_MAP_RELS,
    *TREE_RELS,
)

MAX_SOURCE_BYTES_EACH = 64 * 1024
MAX_SOURCE_BYTES_TOTAL = 2 * 1024 * 1024
MAX_EDGES = 2048
MAX_VIEW_BYTES = 128 * 1024
MAX_INDEX_BYTES = 128 * 1024
MAX_ARTIFACT_BYTES_EACH = 16 * 1024 * 1024
MAX_ARTIFACT_BYTES_TOTAL = 256 * 1024 * 1024
MAX_COMMAND_OUTPUT_BYTES = 1024 * 1024
MAX_RESULT_BYTES = 512 * 1024
MAX_CRYSTAL_CHILD_SECONDS = 115
MAX_CHILD_SECONDS = 180
TARGETS = (128, 129, 256, 257)

GIT_ENV = {
    "PATH": "/usr/bin:/bin",
    "LC_ALL": "C",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_OPTIONAL_LOCKS": "0",
    "GIT_AUTHOR_NAME": "Capacity fixture",
    "GIT_AUTHOR_EMAIL": "capacity@example.invalid",
    "GIT_COMMITTER_NAME": "Capacity fixture",
    "GIT_COMMITTER_EMAIL": "capacity@example.invalid",
    "GIT_AUTHOR_DATE": "2000-01-01T00:00:00+0000",
    "GIT_COMMITTER_DATE": "2000-01-01T00:00:00+0000",
}
CRYSTAL_FIXED_ENV = {
    "PATH": "/opt/homebrew/bin:/opt/homebrew/opt/llvm/bin:/usr/bin:/bin",
    "SDKROOT": "/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk",
    "DEVELOPER_DIR": "/Library/Developer/CommandLineTools",
    "LIBRARY_PATH": "/opt/homebrew/lib",
    "CRYSTAL_LIBRARY_PATH": "/opt/homebrew/lib",
    "LC_ALL": "C",
}


def sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def file_identity(path: Path) -> dict[str, Any]:
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as stream:
        while chunk := stream.read(1024 * 1024):
            size += len(chunk)
            digest.update(chunk)
    if size == 0:
        raise RuntimeError(f"expected a nonempty executable: {path}")
    return {"path": str(path), "bytes": size, "sha256": digest.hexdigest()}


def canonical(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")


def choose_fresh_namespace() -> Path:
    base = Path(tempfile.gettempdir()) / "current-v4-capacity-profile-v2-real-integration-20261009"
    for index in range(1, 100):
        candidate = Path(f"{base}-{index:02d}")
        if not candidate.exists() and not candidate.is_symlink():
            return candidate
    raise RuntimeError("no fresh private capacity integration namespace is available")


def read_regular(path: Path, cap: int) -> bytes:
    if path.is_symlink() or not path.is_file():
        raise RuntimeError(f"expected a nonsymlink regular input: {path}")
    data = path.read_bytes()
    if len(data) > cap:
        raise RuntimeError(f"bounded input exceeded its fixed cap: {path}")
    return data


def write_exclusive(path: Path, data: bytes, mode: int = 0o600) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        offset = 0
        while offset < len(data):
            count = os.write(fd, data[offset:])
            if count <= 0:
                raise OSError("short private file write")
            offset += count
        os.fsync(fd)
    finally:
        os.close(fd)


def module_at(name: str, path: Path) -> types.ModuleType:
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load exact source module: {path}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def run_command(
    argv: list[str], *,
    cwd: Path,
    transcript: list[dict[str, Any]],
    env: dict[str, str] | None = None,
    timeout: int = MAX_CHILD_SECONDS,
    expected_code: int | None = 0,
    label: str,
) -> tuple[bytes, bytes, int]:
    if not argv or any(type(item) is not str or "\x00" in item for item in argv):
        raise RuntimeError(f"{label} has an invalid argument vector")
    started = time.monotonic()
    try:
        result = subprocess.run(
            argv,
            cwd=cwd,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"{label} exceeded its {timeout}-second child bound") from exc
    elapsed = time.monotonic() - started
    combined = len(result.stdout) + len(result.stderr)
    if combined > MAX_COMMAND_OUTPUT_BYTES:
        raise RuntimeError(f"{label} output exceeded its 1 MiB capture bound")
    transcript.append({
        "label": label,
        "argv": argv,
        "cwd": str(cwd),
        "exit_code": result.returncode,
        "elapsed_seconds": round(elapsed, 6),
        "stdout_bytes": len(result.stdout),
        "stdout_sha256": sha(result.stdout),
        "stdout_preview": result.stdout.decode("utf-8", "replace")[:240],
        "stderr_bytes": len(result.stderr),
        "stderr_sha256": sha(result.stderr),
        "stderr_preview": result.stderr.decode("utf-8", "replace")[:240],
    })
    if expected_code is not None and result.returncode != expected_code:
        raise RuntimeError(
            f"{label} returned {result.returncode}, expected {expected_code}; "
            f"stderr preview={result.stderr.decode('utf-8', 'replace')[:240]!r}"
        )
    return result.stdout, result.stderr, result.returncode


def git(root: Path, args: list[str], transcript: list[dict[str, Any]], *,
        expected_code: int | None = 0, label: str = "fixture-git") -> bytes:
    stdout, _stderr, _code = run_command(
        [str(GIT), "-C", str(root), *args],
        cwd=root,
        env=GIT_ENV,
        timeout=30,
        expected_code=expected_code,
        transcript=transcript,
        label=label,
    )
    return stdout


def baseline_blob(path: str, transcript: list[dict[str, Any]]) -> bytes:
    stdout, _stderr, _code = run_command(
        [str(GIT), "-C", str(REPO), "cat-file", "blob", f"{BASELINE_SOURCE_HEAD}:{path}"],
        cwd=REPO,
        env=GIT_ENV,
        timeout=15,
        transcript=transcript,
        label="read-frozen-baseline-source",
    )
    if len(stdout) > MAX_SOURCE_BYTES_EACH:
        raise RuntimeError(f"frozen baseline source exceeds the per-file cap: {path}")
    return stdout


def git_file_snapshot(root: Path, paths: tuple[str, ...], transcript: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    observed: dict[str, dict[str, Any]] = {}
    for relative in paths:
        raw = read_regular(root / relative, 2 * 1024 * 1024)
        observed[relative] = {"bytes": len(raw), "sha256": sha(raw)}
    return observed


def fixture_state(fixture: dict[str, Any], transcript: list[dict[str, Any]], *, members: int) -> str:
    root: Path = fixture["repo"]
    status = git(root, ["status", "--porcelain=v1", "--untracked-files=all"], transcript,
                 label=f"fixture-status-{members}")
    if status:
        raise RuntimeError(f"the isolated {members}-member source fixture is dirty")
    tracked = set(git(root, ["ls-files"], transcript, label=f"fixture-roster-{members}")
                  .decode("utf-8", "strict").splitlines())
    expected = set(TOOL_RELS) | set(fixture["source_paths"]) | {
        f"{PIN_REL}/{path}" for path in fixture["pin_sources"]
    }
    if tracked != expected:
        raise RuntimeError(f"the isolated {members}-member fixture has an unexpected tracked roster")
    source_rows = set(git(root, ["ls-files", "--", "src"], transcript,
                          label=f"fixture-source-roster-{members}")
                      .decode("utf-8", "strict").splitlines())
    if source_rows != fixture["source_paths"] or len(source_rows) != members:
        raise RuntimeError(f"the isolated fixture does not have exactly {members} tracked source files")
    head = git(root, ["rev-parse", "HEAD"], transcript, label=f"fixture-head-{members}")
    head_text = head.decode("ascii", "strict").strip()
    if not re.fullmatch(r"[0-9a-f]{40}", head_text) or head_text == BASELINE_SOURCE_HEAD:
        raise RuntimeError("fixture HEAD is not a distinct committed Git identity")
    fixture["head"] = head_text
    return head_text


def init_fixture(
    private: Path,
    template: dict[str, Any],
    tool_bytes: dict[str, bytes],
    transcript: list[dict[str, Any]],
) -> dict[str, Any]:
    area = private / "fixtures"
    area.mkdir(mode=0o700)
    root = area / "authenticated-source-graph"
    root.mkdir(mode=0o700)
    copied: set[str] = set()
    for relative, raw in tool_bytes.items():
        write_exclusive(root / relative, raw, 0o644)
        copied.add(relative)

    original_sources: dict[str, bytes] = {}
    source_paths: set[str] = set()
    for row in template["members"]:
        relative = row["path"]
        raw = baseline_blob(relative, transcript)
        if (len(raw), sha(raw)) != (row["bytes"], row["sha256"]):
            raise RuntimeError(f"the pinned 1ff source blob differs from the authenticated closure: {relative}")
        if relative == UNBOUND_HOST and relative in tool_bytes:
            raise RuntimeError("the capacity host unexpectedly overlaps a copied tooling path")
        write_exclusive(root / relative, raw, 0o644)
        original_sources[relative] = raw
        source_paths.add(relative)
        copied.add(relative)
    if UNBOUND_HOST not in source_paths:
        raise RuntimeError("the pinned unbound literal-require host is absent from the authentic closure")

    pin_sources: dict[str, tuple[int, str]] = {}
    for edge in template["edges"]:
        if edge["classification"] != "external":
            continue
        pinned = edge["pinned_source"]
        relative = pinned["path"]
        raw = read_regular(PIN_SOURCE / "src" / relative, MAX_SOURCE_BYTES_EACH)
        identity = (pinned["bytes"], pinned["sha256"])
        if (len(raw), sha(raw)) != identity:
            raise RuntimeError(f"pinned Crystal source differs from the authenticated manifest: {relative}")
        previous = pin_sources.get(relative)
        if previous is not None and previous != identity:
            raise RuntimeError(f"repeated Pin path has inconsistent authenticated identities: {relative}")
        if previous is None:
            write_exclusive(root / PIN_REL / relative, raw, 0o644)
            pin_sources[relative] = identity
            copied.add(f"{PIN_REL}/{relative}")

    if copied != set(TOOL_RELS) | source_paths | {f"{PIN_REL}/{path}" for path in pin_sources}:
        raise RuntimeError("fixture path roster differs from its closed tools/source/Pin inputs")
    git(root, ["init", "-q"], transcript, label="fixture-init")
    git(root, ["add", "--", *sorted(copied)], transcript, label="fixture-add-authenticated-127")
    git(root, ["commit", "-q", "-m", "authenticated 127-member source baseline"], transcript,
        label="fixture-commit-127")
    fixture: dict[str, Any] = {
        "area": area,
        "repo": root.resolve(strict=True),
        "pin_sources": pin_sources,
        "source_paths": source_paths,
        "original_sources": original_sources,
        "history": {},
        "source_paths_at": {},
    }
    head = fixture_state(fixture, transcript, members=127)
    fixture["history"][127] = head
    fixture["source_paths_at"][127] = set(source_paths)
    return fixture


def advance_fixture(
    fixture: dict[str, Any],
    transcript: list[dict[str, Any]],
    *,
    target_members: int,
) -> None:
    current = len(fixture["source_paths"])
    if target_members not in TARGETS or target_members <= current:
        raise RuntimeError(f"fixture graph must advance to a later reviewed target, got {target_members}")
    root: Path = fixture["repo"]
    host_raw = fixture["original_sources"][UNBOUND_HOST]
    scanner = module_at(f"fixture_scanner_{target_members}", root / SCANNER_REL)
    if scanner._header_requires(host_raw.decode("utf-8", "strict"), is_root=False):
        raise RuntimeError("frozen unbound require host already carries header directives")
    extra_count = target_members - 127
    lines = [f'require "../capacity_profile_v2/member_{index:03d}"' for index in range(extra_count)]
    changed_host = ("\n".join(lines) + "\n").encode("ascii") + host_raw
    if len(changed_host) > MAX_SOURCE_BYTES_EACH:
        raise RuntimeError("expanded unbound require host exceeds the unchanged 64 KiB cap")
    (root / UNBOUND_HOST).write_bytes(changed_host)

    new_paths: list[str] = []
    for index in range(extra_count):
        relative = f"{UNBOUND_DIR}/member_{index:03d}.cr"
        target = root / relative
        if not target.exists():
            data = f"# tracked capacity fixture leaf {index:03d}\n".encode("ascii")
            write_exclusive(target, data, 0o644)
            new_paths.append(relative)
        fixture["source_paths"].add(relative)
    parsed = scanner._header_requires(changed_host.decode("utf-8", "strict"), is_root=False)
    expected = [(index, f"../capacity_profile_v2/member_{index:03d}") for index in range(extra_count)]
    if parsed != expected:
        raise RuntimeError("production scanner directives differ from the exact ordered capacity fixture")
    git(root, ["add", "--", UNBOUND_HOST, *new_paths], transcript,
        label=f"fixture-add-sources-{target_members}")
    git(root, ["commit", "-q", "-m", f"extend literal source graph to {target_members}"], transcript,
        label=f"fixture-commit-{target_members}")
    head = fixture_state(fixture, transcript, members=target_members)
    fixture["history"][target_members] = head
    fixture["source_paths_at"][target_members] = set(fixture["source_paths"])


def derive_graph(
    fixture: dict[str, Any],
    template: dict[str, Any],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, int]]:
    root: Path = fixture["repo"]
    scanner = module_at(f"graph_scanner_{len(fixture['source_paths'])}", root / SCANNER_REL)
    pin_rows = {
        edge["pinned_source"]["path"]: edge["pinned_source"]
        for edge in template["edges"]
        if edge["classification"] == "external"
    }
    members: list[dict[str, Any]] = []
    edges: list[dict[str, Any]] = []
    visited: set[str] = set()
    active: set[str] = set()
    source_total = 0

    def visit(relative: str) -> None:
        nonlocal source_total
        if relative in active:
            raise RuntimeError(f"capacity fixture unexpectedly contains a require cycle: {relative}")
        if relative in visited:
            return
        data = read_regular(root / relative, MAX_SOURCE_BYTES_EACH)
        source_total += len(data)
        if source_total > MAX_SOURCE_BYTES_TOTAL:
            raise RuntimeError("fixture crosses the unchanged 2 MiB total source bound")
        members.append({"order": len(members), "path": relative, "bytes": len(data), "sha256": sha(data)})
        active.add(relative)
        source = data.decode("utf-8", "strict")
        directives = scanner._header_requires(source, is_root=(relative == template["scope"]["root"]))
        for ordinal, (line_index, literal) in enumerate(directives):
            walk_order = len(edges)
            if literal.startswith("./") or literal.startswith("../"):
                target_path = scanner._canonical_source_path(root, root / relative, literal)
                target = target_path.relative_to(root).as_posix()
                edges.append({
                    "classification": "local", "line": line_index + 1, "literal": literal,
                    "ordinal": ordinal, "owner": relative, "target": target,
                    "walk_order": walk_order,
                })
                visit(target)
            else:
                pinned = pin_rows.get(literal + ".cr")
                if pinned is None:
                    raise RuntimeError(f"external literal lacks the authenticated Pin row: {literal}")
                edges.append({
                    "classification": "external", "line": line_index + 1, "literal": literal,
                    "ordinal": ordinal, "owner": relative, "pinned_source": copy.deepcopy(pinned),
                    "resolution_status": "pinned_crystal_stdlib", "walk_order": walk_order,
                })
        active.remove(relative)
        visited.add(relative)

    visit(template["scope"]["root"])
    counts = {
        "cycle_back_edges": 0,
        "external_edges": sum(edge["classification"] == "external" for edge in edges),
        "external_names": len({edge["literal"] for edge in edges if edge["classification"] == "external"}),
        "local_edges": sum(edge["classification"] == "local" for edge in edges),
        "members": len(members),
        "source_bytes": source_total,
        "unresolved_inputs": 0,
    }
    if {row["path"] for row in members} != fixture["source_paths"]:
        raise RuntimeError("actual literal-require walk differs from the exact tracked source inventory")
    if len(edges) > MAX_EDGES:
        raise RuntimeError("fixture crosses the unchanged 2048-edge bound")
    return members, edges, counts


def closure_digest(document: dict[str, Any]) -> str:
    record = {
        "root": document["scope"]["root"],
        "members": document["members"],
        "edges": document["edges"],
        "counts": document["counts"],
    }
    return sha(canonical(record))


def materialize_manifest(
    template: dict[str, Any],
    fixture: dict[str, Any],
    *,
    profile: str,
    members: list[dict[str, Any]],
    edges: list[dict[str, Any]],
    counts: dict[str, int],
) -> tuple[dict[str, Any], bytes, str]:
    if profile not in (V1, V2):
        raise RuntimeError(f"unsupported test profile: {profile}")
    document = copy.deepcopy(template)
    document["schema"] = profile
    document["repository"].update({
        "root": str(fixture["repo"]),
        "head": fixture["head"],
        "dirty_src_paths": [],
        "captured_source_bytes_revalidated": True,
        "head_revalidated_after_scan": True,
    })
    document["pinned_crystal"]["source_src_root"] = str(fixture["repo"] / PIN_REL)
    document["scope"]["limits"] = {
        "edges": MAX_EDGES,
        "members": 128 if profile == V1 else 256,
        "source_bytes_each": MAX_SOURCE_BYTES_EACH,
        "source_bytes_total": MAX_SOURCE_BYTES_TOTAL,
    }
    document["members"] = members
    document["edges"] = edges
    document["counts"] = counts
    comparison = document["comparison_to_prior_scratch"]
    comparison["current_counts"] = copy.deepcopy(counts)
    prior = comparison["prior"]["reported_counts"]
    comparison["count_deltas_current_minus_prior"] = {
        key: counts[key] - prior[key]
        for key in ("external_edges", "external_names", "local_edges", "members", "source_bytes")
    }
    comparison["root_changed_since_prior"] = True
    closure_sha = closure_digest(document)
    raw = canonical(document)
    if len(raw) > 1024 * 1024:
        raise RuntimeError("source closure manifest exceeds the unchanged 1 MiB bound")
    return document, raw, closure_sha


def store_profile_input(
    private: Path,
    fixture: dict[str, Any],
    *,
    members_count: int,
    profile: str,
    document: dict[str, Any],
    raw: bytes,
    closure_sha: str,
) -> dict[str, Any]:
    manifest_sha = sha(raw)
    label = f"{profile.rsplit('/', 1)[-1]}-{members_count}"
    manifest_path = private / "artifacts" / "manifests" / f"{label}.json"
    write_exclusive(manifest_path, raw)
    return {
        "label": label,
        "members": members_count,
        "profile": profile,
        "document": document,
        "manifest_raw": raw,
        "manifest_path": manifest_path,
        "manifest_sha256": manifest_sha,
        "closure_sha256": closure_sha,
        "head": fixture["head"],
        "repo_root": fixture["repo"],
        "pin": {"version": PIN_VERSION, "commit": PIN_COMMIT, "tree": PIN_TREE},
    }


def prepare_view(
    profile_input: dict[str, Any],
    *,
    private: Path,
    schema_path: Path,
    transcript: list[dict[str, Any]],
    expected_success: bool,
) -> dict[str, Any] | dict[str, str]:
    output_path = private / "artifacts" / "views" / f"{profile_input['label']}.json"
    output_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    argv = [
        str(PYTHON), "-I", "-B", "-S",
        str(profile_input["repo_root"] / PREPARE_REL),
        "--repo-root", str(profile_input["repo_root"]),
        "--manifest", str(profile_input["manifest_path"]),
        "--manifest-sha256", profile_input["manifest_sha256"],
        "--closure-sha256", profile_input["closure_sha256"],
        "--head", profile_input["head"],
        "--pin-version", profile_input["pin"]["version"],
        "--pin-commit", profile_input["pin"]["commit"],
        "--pin-tree", profile_input["pin"]["tree"],
        "--schema-map", str(schema_path),
        "--output", str(output_path),
    ]
    stdout, stderr, code = run_command(
        argv,
        cwd=profile_input["repo_root"],
        env={"PATH": "/usr/bin:/bin", "LC_ALL": "C"},
        timeout=MAX_CHILD_SECONDS,
        expected_code=0 if expected_success else None,
        transcript=transcript,
        label=f"prepare-{profile_input['label']}",
    )
    if expected_success:
        try:
            summary = json.loads(stdout.decode("utf-8", "strict"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise RuntimeError(f"view preparer did not emit its bounded success JSON: {exc}") from exc
        if code != 0 or summary.get("status") != "VerifiedViewPublished":
            raise RuntimeError(f"view preparer did not publish {profile_input['label']}")
        raw_view = read_regular(output_path, MAX_VIEW_BYTES)
        if sha(raw_view) != summary.get("view_sha256") or len(raw_view) > MAX_VIEW_BYTES:
            raise RuntimeError("view preparer receipt differs from published view bytes")
        return {
            "path": output_path,
            "raw": raw_view,
            "sha256": sha(raw_view),
            "bytes": len(raw_view),
            "summary": summary,
        }
    if code == 0 or output_path.exists():
        raise RuntimeError(f"refused profile {profile_input['label']} published a verified view")
    message = (stderr.decode("utf-8", "replace") + stdout.decode("utf-8", "replace")).strip()
    if "manifest member list" not in message or "roster size" not in message:
        raise RuntimeError(f"{profile_input['label']} failed outside the intended profile member cap: {message[:240]}")
    return {"exit_code": code, "message": message[:240]}


def verified_view_from_document(
    manifest_module: types.ModuleType,
    document: dict[str, Any],
    *,
    manifest_sha: str,
    closure_sha: str,
) -> dict[str, Any]:
    members = tuple(
        manifest_module.SourceMember(row["order"], row["path"], row["bytes"], row["sha256"])
        for row in document["members"]
    )
    edges = []
    for row in document["edges"]:
        if row["classification"] == "local":
            edges.append(manifest_module.SourceEdge(
                "local", row["line"], row["literal"], row["ordinal"], row["owner"], row["walk_order"],
                target=row["target"],
            ))
        else:
            pinned = row["pinned_source"]
            edges.append(manifest_module.SourceEdge(
                "external", row["line"], row["literal"], row["ordinal"], row["owner"], row["walk_order"],
                resolution_status=row["resolution_status"],
                pinned_source=manifest_module.PinnedSource(
                    pinned["bytes"], pinned["path"], pinned["resolution_basis"], pinned["sha256"],
                ),
            ))
    frozen_counts = manifest_module.SourceCounts(**document["counts"])
    return manifest_module.VerifiedSourceClosure(
        document["schema"], document["scope"]["root"], document["repository"]["head"],
        (PIN_VERSION, PIN_COMMIT, PIN_TREE), members, tuple(edges), frozen_counts,
        closure_sha, manifest_sha,
    ).verified_view()


def wrap_view(
    wire: types.ModuleType,
    schema: dict[str, Any],
    *,
    profile_input: dict[str, Any],
    view_payload: dict[str, Any],
) -> bytes:
    return wire.canonical_json({
        "schema": wire.VIEW_SCHEMA,
        "manifest_sha256": profile_input["manifest_sha256"],
        "closure_sha256": profile_input["closure_sha256"],
        "head": profile_input["head"],
        "pin": profile_input["pin"],
        "schema_sha256": schema["_schema_sha256"],
        "source_unit_key_policy": schema["source_unit_key_policy"],
        "view": view_payload,
    })


def validate_view(
    wire: types.ModuleType,
    raw: bytes,
    *,
    profile_input: dict[str, Any],
    schema_sha: str,
) -> dict[str, Any]:
    return wire.validate_verified_view(
        raw,
        expected_sha256=sha(raw),
        expected_manifest_sha256=profile_input["manifest_sha256"],
        expected_closure_sha256=profile_input["closure_sha256"],
        expected_head=profile_input["head"],
        expected_pin=profile_input["pin"],
        expected_schema_sha256=schema_sha,
    )


def make_crystal_env(repo_root: Path, runtime: Path, label: str) -> dict[str, str]:
    temp_root = runtime / f"tmp-{label}"
    cache_root = runtime / "crystal-cache"
    xdg_root = runtime / "xdg-cache"
    for path in (temp_root, cache_root, xdg_root):
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
    env = os.environ.copy()
    env.update(CRYSTAL_FIXED_ENV)
    env.update({
        "CRYSTAL_CACHE_DIR": str(cache_root),
        "TMPDIR": str(temp_root),
        "XDG_CACHE_HOME": str(xdg_root),
        "CRYSTAL_PATH": f"{repo_root / 'src'}:{PIN_SOURCE / 'lib'}:{PIN_SOURCE / 'src'}",
    })
    return env


def clone_at(
    fixture: dict[str, Any],
    *,
    private: Path,
    target_members: int,
    transcript: list[dict[str, Any]],
) -> Path:
    path = private / "fixtures" / f"checkout-{target_members}"
    if path.exists() or path.is_symlink():
        raise RuntimeError(f"fixture checkout target already exists: {path}")
    git_root: Path = fixture["repo"]
    stdout, _stderr, _code = run_command(
        [str(GIT), "clone", "--quiet", "--shared", "--no-checkout", str(git_root), str(path)],
        cwd=git_root,
        env=GIT_ENV,
        timeout=60,
        expected_code=0,
        transcript=transcript,
        label=f"clone-fixture-{target_members}",
    )
    del stdout
    run_command(
        [str(GIT), "-C", str(path), "checkout", "--quiet", "--detach", fixture["history"][target_members]],
        cwd=path,
        env=GIT_ENV,
        timeout=30,
        expected_code=0,
        transcript=transcript,
        label=f"checkout-fixture-{target_members}",
    )
    canonical_path = path.resolve(strict=True)
    clone_fixture = {
        "repo": canonical_path,
        "pin_sources": fixture["pin_sources"],
        "source_paths": fixture["source_paths_at"][target_members],
    }
    head = fixture_state(clone_fixture, transcript, members=target_members)
    if head != fixture["history"][target_members]:
        raise RuntimeError(f"cloned {target_members}-member fixture has a different Git identity")
    return canonical_path


def crystal_capture_argv(
    binary: Path,
    repo_root: Path,
    view_record: dict[str, Any],
    profile_input: dict[str, Any],
    schema_sha: str,
    output: Path,
) -> list[str]:
    return [
        str(binary),
        "--repo-root", str(repo_root),
        "--verified-view", str(view_record["path"]),
        "--view-sha256", view_record["sha256"],
        "--output-dir", str(output),
        "--manifest-sha256", profile_input["manifest_sha256"],
        "--closure-sha256", profile_input["closure_sha256"],
        "--head", profile_input["head"],
        "--pin-version", PIN_VERSION,
        "--pin-commit", PIN_COMMIT,
        "--pin-tree", PIN_TREE,
        "--schema-sha256", schema_sha,
    ]


def do_capture_and_replay(
    target_members: int,
    *,
    private: Path,
    runtime: Path,
    binary: Path,
    fixture_root: Path,
    profile_input: dict[str, Any],
    view_record: dict[str, Any],
    wire: types.ModuleType,
    schema: dict[str, Any],
    schema_sha: str,
    transcript: list[dict[str, Any]],
) -> dict[str, Any]:
    output = private / "artifacts" / "runs" / f"capture-{target_members}"
    output.mkdir(mode=0o700, parents=True, exist_ok=False)
    argv = crystal_capture_argv(binary, fixture_root, view_record, profile_input, schema_sha, output)
    stdout, _stderr, _code = run_command(
        argv,
        cwd=fixture_root,
        env=make_crystal_env(fixture_root, runtime, f"capture-{target_members}"),
        timeout=MAX_CRYSTAL_CHILD_SECONDS,
        expected_code=0,
        transcript=transcript,
        label=f"capture-all-{target_members}",
    )
    try:
        summary = json.loads(stdout.decode("utf-8", "strict"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise RuntimeError(f"Crystal capture did not emit a JSON summary: {exc}") from exc
    if (
        summary.get("status") != "Complete"
        or summary.get("member_count") != target_members
        or summary.get("published_count") != target_members
        or type(summary.get("index_sha256")) is not str
    ):
        raise RuntimeError(f"Crystal CaptureRunner did not publish the complete {target_members}-member roster")
    if "--member-order" in argv:
        raise RuntimeError("full capacity capture unexpectedly used a single-member probe option")
    verified_view = validate_view(wire, view_record["raw"], profile_input=profile_input, schema_sha=schema_sha)
    index = wire.validate_run_directory(
        output,
        expected_index_sha256=summary["index_sha256"],
        verified_view=verified_view,
        schema=schema,
        repo_root=fixture_root,
    )
    index_bytes = read_regular(output / "run-index.json", MAX_INDEX_BYTES)
    all_names = {path.name for path in output.iterdir()}
    expected_names = {"run-index.json", *(f"member-{index:06d}.json" for index in range(target_members))}
    if all_names != expected_names or len(index["members"]) != target_members:
        raise RuntimeError(f"strict replay did not validate every expected {target_members}-member artifact")
    if len(view_record["raw"]) > MAX_VIEW_BYTES or len(index_bytes) > MAX_INDEX_BYTES:
        raise RuntimeError("actual view or index exceeded its unchanged 128 KiB cap")
    artifact_bytes = sum(path.stat().st_size for path in output.iterdir())
    if artifact_bytes > MAX_ARTIFACT_BYTES_TOTAL:
        raise RuntimeError("actual capture exceeded the unchanged 256 MiB combined artifact cap")
    parse_statuses: dict[str, int] = {}
    projection_statuses: dict[str, int] = {}
    for row in index["members"]:
        parse_statuses[row["parse_status"]] = parse_statuses.get(row["parse_status"], 0) + 1
        projection_statuses[row["projection_status"]] = projection_statuses.get(row["projection_status"], 0) + 1
    return {
        "members": target_members,
        "fixture_head": profile_input["head"],
        "view_bytes": view_record["bytes"],
        "view_sha256": view_record["sha256"],
        "index_bytes": len(index_bytes),
        "index_sha256": sha(index_bytes),
        "run_artifact_bytes": artifact_bytes,
        "artifact_files": len(all_names),
        "strict_replay": "PASS_ALL_ARTIFACTS",
        "parse_statuses": parse_statuses,
        "projection_statuses": projection_statuses,
        "run_directory": str(output),
    }


def expect_wire_rejection(
    wire: types.ModuleType,
    raw: bytes,
    *,
    profile_input: dict[str, Any],
    schema_sha: str,
    expected_text: str,
    label: str,
) -> dict[str, str]:
    try:
        validate_view(wire, raw, profile_input=profile_input, schema_sha=schema_sha)
    except Exception as exc:
        if type(exc).__name__ != "CandidateWireError" or expected_text not in str(exc):
            raise RuntimeError(f"{label} failed outside the intended nested profile cap: {type(exc).__name__}: {exc}") from exc
        return {"type": type(exc).__name__, "message": str(exc)}
    raise RuntimeError(f"{label} unexpectedly accepted its over-cap nested profile")


def crystal_reader_refusal(
    *,
    binary: Path,
    repo_root: Path,
    view_path: Path,
    raw_view: bytes,
    profile_input: dict[str, Any],
    schema_sha: str,
    private: Path,
    runtime: Path,
    transcript: list[dict[str, Any]],
    label: str,
) -> dict[str, str]:
    output = private / "artifacts" / "runs" / f"refusal-{label}"
    if output.exists() or output.is_symlink():
        raise RuntimeError(f"refusal output directory unexpectedly already exists: {output}")
    view_record = {"path": view_path, "raw": raw_view, "sha256": sha(raw_view)}
    stdout, stderr, code = run_command(
        crystal_capture_argv(binary, repo_root, view_record, profile_input, schema_sha, output),
        cwd=repo_root,
        env=make_crystal_env(repo_root, runtime, f"refusal-{label}"),
        timeout=MAX_CRYSTAL_CHILD_SECONDS,
        expected_code=None,
        transcript=transcript,
        label=f"crystal-reader-refusal-{label}",
    )
    message = (stderr + stdout).decode("utf-8", "replace")
    if code != 2 or "candidate tree capture refused" not in message or "member count is outside its integer bound" not in message:
        raise RuntimeError(f"Crystal {label} did not refuse at the nested profile member bound: {message[:240]}")
    if output.exists():
        raise RuntimeError(f"Crystal {label} created an output directory before view admission")
    return {"exit_code": str(code), "message": message[:240]}


def mutation_matrix(
    manifest_module: types.ModuleType,
    fixture: dict[str, Any],
    document: dict[str, Any],
    manifest_raw: bytes,
    closure_sha: str,
) -> list[dict[str, str]]:
    root: Path = fixture["repo"]
    head = fixture["head"]
    expected_pin = (PIN_VERSION, PIN_COMMIT, PIN_TREE)
    results: list[dict[str, str]] = []

    def verify(raw: bytes, expected_closure: str) -> None:
        manifest_module.verify_manifest_bytes(
            raw,
            expected_manifest_sha256=sha(raw),
            expected_closure_sha256=expected_closure,
            repo_root=root,
            expected_head=head,
            expected_pin=expected_pin,
        )

    def rejected(label: str, operation: Any, *, expected_fragment: str | None = None) -> None:
        try:
            operation()
        except Exception as exc:
            if type(exc).__name__ != "ManifestError":
                raise RuntimeError(f"{label} used the wrong rejection layer: {type(exc).__name__}: {exc}") from exc
            message = str(exc)
            if expected_fragment and expected_fragment not in message:
                raise RuntimeError(f"{label} refused outside its intended guard: {message}") from exc
            results.append({"case": label, "result": "REJECTED", "type": type(exc).__name__, "message": message[:180]})
            return
        raise RuntimeError(f"production manifest verifier accepted the {label} mutation")

    valid = manifest_module.verify_manifest_bytes(
        manifest_raw,
        expected_manifest_sha256=sha(manifest_raw),
        expected_closure_sha256=closure_sha,
        repo_root=root,
        expected_head=head,
        expected_pin=expected_pin,
    )
    if (len(valid.members), len(valid.edges)) != (256, 306):
        raise RuntimeError("authentic v2/256 mutation anchor did not verify as 256/306")

    leaf = root / f"{UNBOUND_DIR}/member_128.cr"
    leaf_raw = read_regular(leaf, MAX_SOURCE_BYTES_EACH)
    leaf.write_bytes(leaf_raw + b"# changed source bytes\n")
    try:
        rejected("altered-source", lambda: verify(manifest_raw, closure_sha), expected_fragment="source")
    finally:
        leaf.write_bytes(leaf_raw)

    altered_hash = copy.deepcopy(document)
    hash_row = next(row for row in altered_hash["members"] if row["path"] == f"{UNBOUND_DIR}/member_128.cr")
    hash_row["sha256"] = "0" * 64 if hash_row["sha256"] != "0" * 64 else "1" * 64
    altered_hash_raw = canonical(altered_hash)
    rejected(
        "altered-hash",
        lambda: verify(altered_hash_raw, closure_digest(altered_hash)),
        expected_fragment="source",
    )

    altered_order = copy.deepcopy(document)
    altered_order["members"][1], altered_order["members"][2] = altered_order["members"][2], altered_order["members"][1]
    altered_order_raw = canonical(altered_order)
    rejected("altered-order", lambda: verify(altered_order_raw, closure_digest(altered_order)), expected_fragment="order")

    duplicate = copy.deepcopy(document)
    duplicate["members"][-1]["path"] = duplicate["members"][-2]["path"]
    duplicate_raw = canonical(duplicate)
    rejected("duplicate-member", lambda: verify(duplicate_raw, closure_digest(duplicate)), expected_fragment="duplicate")

    altered_edge = copy.deepcopy(document)
    host_edge = next(
        edge for edge in altered_edge["edges"]
        if edge["classification"] == "local" and edge["owner"] == UNBOUND_HOST
    )
    wrong_target = f"{UNBOUND_DIR}/member_128.cr"
    if host_edge["target"] == wrong_target:
        wrong_target = f"{UNBOUND_DIR}/member_127.cr"
    host_edge["target"] = wrong_target
    altered_edge_raw = canonical(altered_edge)
    rejected("altered-edge", lambda: verify(altered_edge_raw, closure_digest(altered_edge)), expected_fragment="edge")

    leaf.unlink()
    try:
        rejected("removed-source", lambda: verify(manifest_raw, closure_sha), expected_fragment="unresolved local require")
    finally:
        leaf.write_bytes(leaf_raw)

    leaf.unlink()
    os.symlink("member_127.cr", leaf)
    try:
        rejected("symlink-source", lambda: verify(manifest_raw, closure_sha), expected_fragment="symlink")
    finally:
        leaf.unlink()
        leaf.write_bytes(leaf_raw)

    verify(manifest_raw, closure_sha)
    status = git(root, ["status", "--porcelain=v1", "--untracked-files=all"], [], label="mutation-restoration-status")
    if status:
        raise RuntimeError("mutation matrix did not restore the clean authentic 256-member fixture")
    return results


def extract_assignments(path: Path) -> dict[str, Any]:
    tree = ast.parse(read_regular(path, 2 * 1024 * 1024).decode("utf-8", "strict"), filename=str(path))
    values: dict[str, Any] = {}

    def integer_expression(node: ast.expr) -> int | None:
        if isinstance(node, ast.Constant) and type(node.value) is int:
            return node.value
        if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Mult):
            left = integer_expression(node.left)
            right = integer_expression(node.right)
            if left is not None and right is not None:
                return left * right
        return None

    def assignment_value(node: ast.expr) -> Any:
        try:
            return ast.literal_eval(node)
        except (ValueError, TypeError):
            return integer_expression(node)

    for node in tree.body:
        if isinstance(node, ast.Assign):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    value = assignment_value(node.value)
                    if value is not None:
                        values[target.id] = value
        elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            value = assignment_value(node.value)
            if value is not None:
                values[node.target.id] = value
    return values


def assert_unchanged_caps(
    private: Path,
    tool_bytes: dict[str, bytes],
    schema_module: types.ModuleType,
    wire: types.ModuleType,
    manifest_module: types.ModuleType,
) -> dict[str, Any]:
    schema_map_path = private / "fixtures" / "authenticated-source-graph" / SCHEMA_MAP_REL
    schema, schema_sha = schema_module.load_verified_schema_binding(
        private / "fixtures" / "authenticated-source-graph",
        schema_map_path,
    )
    capture_limits = schema["capture_limits"]
    expected_capture_limits = {
        "artifact_bytes_per_member": MAX_ARTIFACT_BYTES_EACH,
        "artifact_bytes_per_run": MAX_ARTIFACT_BYTES_TOTAL,
        "run_index_bytes": MAX_INDEX_BYTES,
        "members": 256,
        "source_bytes_per_member": MAX_SOURCE_BYTES_EACH,
        "source_bytes_per_run": MAX_SOURCE_BYTES_TOTAL,
        "verified_view_bytes": MAX_VIEW_BYTES,
    }
    if capture_limits != expected_capture_limits:
        raise RuntimeError("candidate-v4 capture map changed a capacity or unrelated hard limit")
    if wire.MAX_SOURCE_BYTES_EACH != MAX_SOURCE_BYTES_EACH or wire.MAX_SOURCE_BYTES_TOTAL != MAX_SOURCE_BYTES_TOTAL:
        raise RuntimeError("Python wire source byte limits changed")
    if wire.MAX_VIEW_BYTES != MAX_VIEW_BYTES or wire.MAX_RUN_INDEX_BYTES != MAX_INDEX_BYTES:
        raise RuntimeError("Python wire view/index byte limits changed")
    if wire.MAX_ARTIFACT_BYTES_EACH != MAX_ARTIFACT_BYTES_EACH or wire.MAX_ARTIFACT_BYTES_TOTAL != MAX_ARTIFACT_BYTES_TOTAL:
        raise RuntimeError("Python wire artifact limits changed")
    manifest_types = module_at(
        "capacity_manifest_types", private / "fixtures" / "authenticated-source-graph" / MANIFEST_RELS[0]
    )
    if (
        manifest_types.MAX_HISTORICAL_MEMBERS != 128
        or manifest_types.MAX_MEMBERS != 256
        or manifest_types.MAX_SOURCE_BYTES_EACH != MAX_SOURCE_BYTES_EACH
        or manifest_types.MAX_SOURCE_BYTES_TOTAL != MAX_SOURCE_BYTES_TOTAL
        or manifest_types.MAX_EDGES != MAX_EDGES
        or manifest_types.MAX_VERIFIED_VIEW_BYTES != MAX_VIEW_BYTES
    ):
        raise RuntimeError("static manifest profile bounds differ from the reviewed profile split")
    census_constants = extract_assignments(private / "fixtures" / "authenticated-source-graph" / "tools/candidate/current_v4_census_validation.py") if "tools/candidate/current_v4_census_validation.py" in tool_bytes else {}
    operation_constants = extract_assignments(private / "fixtures" / "authenticated-source-graph" / "tools/candidate/current_v4_candidate_operations.py") if "tools/candidate/current_v4_candidate_operations.py" in tool_bytes else {}
    crystal_model = read_regular(private / "fixtures" / "authenticated-source-graph" / "tools/candidate/source_closure_candidate_tree/model.cr", 128 * 1024).decode("utf-8", "strict")
    crystal_expected = {
        "MAX_VIEW_BYTES": MAX_VIEW_BYTES,
        "MAX_MEMBERS": 256,
        "MAX_STATIC_V1_MEMBERS": 128,
        "MAX_SOURCE_BYTES_EACH": MAX_SOURCE_BYTES_EACH,
        "MAX_SOURCE_BYTES_TOTAL": MAX_SOURCE_BYTES_TOTAL,
        "MAX_ARTIFACT_BYTES_EACH": MAX_ARTIFACT_BYTES_EACH,
        "MAX_ARTIFACT_BYTES_TOTAL": MAX_ARTIFACT_BYTES_TOTAL,
        "MAX_RUN_INDEX_BYTES": MAX_INDEX_BYTES,
    }
    observed_crystal: dict[str, int] = {}
    for name, expression in re.findall(
        r"^\s{2}(MAX_[A-Z0-9_]+)\s*=\s*([0-9_]+(?:\s*\*\s*[0-9_]+)*)\s*$",
        crystal_model,
        re.MULTILINE,
    ):
        factors = [int(piece.replace("_", "")) for piece in expression.split("*")]
        observed_crystal[name] = 1
        for factor in factors:
            observed_crystal[name] *= factor
    if any(observed_crystal.get(name) != value for name, value in crystal_expected.items()):
        raise RuntimeError("Crystal view/capture reader changed a profile or unrelated byte cap")
    if census_constants and (
        census_constants.get("MAX_INPUTS") != 320
        or census_constants.get("MAX_SOURCE_BYTES") != MAX_SOURCE_BYTES_EACH
        or census_constants.get("MAX_TOTAL_SOURCE_BYTES") != MAX_SOURCE_BYTES_TOTAL
        or census_constants.get("MAX_EDGES") != MAX_EDGES
    ):
        raise RuntimeError("current-v4 census input or unchanged source/edge caps differ")
    if operation_constants and (
        operation_constants.get("MAX_VIEW_BYTES") != MAX_VIEW_BYTES
        or operation_constants.get("MAX_RUN_INDEX_BYTES") != MAX_INDEX_BYTES
        or operation_constants.get("MAX_MEMBER_ARTIFACT_BYTES") != MAX_ARTIFACT_BYTES_EACH
        or operation_constants.get("MAX_RUN_ARTIFACT_BYTES") != MAX_ARTIFACT_BYTES_TOTAL
    ):
        raise RuntimeError("current-v4 operation reader changed an unrelated capture cap")
    return {
        "schema_map_sha256": schema_sha,
        "schema_map_capture_limits": capture_limits,
        "static_v1_members": 128,
        "static_v2_members": 256,
        "source_bytes_each": MAX_SOURCE_BYTES_EACH,
        "source_bytes_total": MAX_SOURCE_BYTES_TOTAL,
        "edges": MAX_EDGES,
        "view_bytes": MAX_VIEW_BYTES,
        "index_bytes": MAX_INDEX_BYTES,
        "artifact_bytes_each": MAX_ARTIFACT_BYTES_EACH,
        "artifact_bytes_total": MAX_ARTIFACT_BYTES_TOTAL,
        "census_input_paths": census_constants.get("MAX_INPUTS"),
    }


def main() -> int:
    started = time.monotonic()
    if REPO.resolve(strict=True) != REPO or not PYTHON.is_file() or PYTHON.is_symlink():
        raise RuntimeError("checker or fixed Python runtime path is not canonical")
    private = choose_fresh_namespace()
    private.mkdir(mode=0o700)
    (private / "artifacts").mkdir(mode=0o700)
    runtime = private / "runtime"
    runtime.mkdir(mode=0o700)
    transcript: list[dict[str, Any]] = []

    head_raw, _stderr, _code = run_command(
        [str(GIT), "-C", str(REPO), "rev-parse", "HEAD"],
        cwd=REPO,
        env=GIT_ENV,
        timeout=15,
        transcript=transcript,
        label="observed-checkout-head",
    )
    observed_head = head_raw.decode("ascii", "strict").strip()
    template_raw = read_regular(TEMPLATE, 1024 * 1024)
    if sha(template_raw) != TEMPLATE_SHA256:
        raise RuntimeError("authenticated 127-member source manifest digest changed")
    template = json.loads(template_raw.decode("utf-8", "strict"))
    if (
        template["schema"] != V1
        or template["repository"]["head"] != TEMPLATE_SOURCE_HEAD
        or template["counts"] != {
            "cycle_back_edges": 0,
            "external_edges": 19,
            "external_names": 5,
            "local_edges": 158,
            "members": 127,
            "source_bytes": 1_317_780,
            "unresolved_inputs": 0,
        }
        or len(template["members"]) != 127
        or len(template["edges"]) != 177
    ):
        raise RuntimeError("authenticated source template differs from the frozen 127/177 baseline")
    if observed_head == BASELINE_SOURCE_HEAD:
        # At the requested source baseline, tie the historical fixture directly
        # to the live checkout. Later checkouts use the pinned Git tree below.
        for row in template["members"]:
            current = read_regular(REPO / row["path"], MAX_SOURCE_BYTES_EACH)
            if (len(current), sha(current)) != (row["bytes"], row["sha256"]):
                raise RuntimeError(f"live 1ff source differs from the authenticated 127-member row: {row['path']}")
    baseline_schema_maps: dict[str, dict[str, Any]] = {}
    for relative in SCHEMA_MAP_RELS[:3]:
        live = read_regular(REPO / relative, 256 * 1024)
        historical = baseline_blob(relative, transcript)
        if live != historical:
            raise RuntimeError(f"historical candidate map bytes changed from the frozen Git source: {relative}")
        baseline_schema_maps[relative] = {"bytes": len(live), "sha256": sha(live)}

    tool_bytes = {
        relative: read_regular(REPO / relative, 2 * 1024 * 1024)
        for relative in TOOL_RELS
    }
    tool_before = {path: {"bytes": len(data), "sha256": sha(data)} for path, data in tool_bytes.items()}
    if tool_bytes[SCANNER_REL] and sha(tool_bytes[SCANNER_REL]) != template["scanner"]["sha256"]:
        raise RuntimeError("current production scanner bytes differ from the authenticated template binding")
    crystal_digest = hashlib.sha256()
    crystal_size = 0
    with PIN_CRYSTAL.open("rb") as crystal_stream:
        while chunk := crystal_stream.read(1024 * 1024):
            crystal_size += len(chunk)
            crystal_digest.update(chunk)
    if crystal_size == 0 or crystal_digest.hexdigest() != PIN_CRYSTAL_SHA256:
        raise RuntimeError("pinned Crystal executable digest differs from the reviewed toolchain identity")

    schema_module_live = module_at("capacity_schema_loader_live", REPO / SCHEMA_LOADER_REL)
    live_schema, live_schema_sha = schema_module_live.load_verified_schema_binding(REPO, REPO / SCHEMA_MAP_REL)
    coverage_paths = {row["path"] for row in live_schema["coverage_sources"]}
    if len(coverage_paths) != 25 or UNBOUND_HOST in coverage_paths:
        raise RuntimeError("capacity host is schema-bound or current-v4 coverage roster differs from 25 sources")
    for relative in coverage_paths:
        historical = baseline_blob(relative, transcript)
        if sha(historical) != live_schema_module_live_hash(live_schema, relative):
            raise RuntimeError(f"schema-bound source is not preserved at the frozen baseline: {relative}")
    if observed_head == BASELINE_SOURCE_HEAD:
        live_fixture = {
            "repo": REPO,
            "source_paths": {row["path"] for row in template["members"]},
        }
        live_members, live_edges, live_counts = derive_graph(live_fixture, template)
        if (live_members, live_edges, live_counts) != (template["members"], template["edges"], template["counts"]):
            raise RuntimeError("live production scanner walk differs from the authenticated 127-member closure")

    fixture = init_fixture(private, template, tool_bytes, transcript)
    base_members, base_edges, base_counts = derive_graph(fixture, template)
    if (base_members, base_edges, base_counts) != (template["members"], template["edges"], template["counts"]):
        raise RuntimeError("fresh isolated Git fixture does not reproduce the exact authenticated 127-member graph")

    manifest_module = module_at(
        "capacity_manifest_facade",
        fixture["repo"] / "tools/candidate/source_closure_manifest.py",
    )
    schema_module = module_at("capacity_schema_loader", fixture["repo"] / SCHEMA_LOADER_REL)
    wire = module_at("capacity_candidate_wire", fixture["repo"] / WIRE_REL)
    cap_record = assert_unchanged_caps(private, tool_bytes, schema_module, wire, manifest_module)
    schema_path = fixture["repo"] / SCHEMA_MAP_REL
    schema, schema_sha = schema_module.load_verified_schema_binding(fixture["repo"], schema_path)
    schema["_schema_sha256"] = schema_sha

    profile_inputs: dict[tuple[str, int], dict[str, Any]] = {}
    prepared_views: dict[tuple[str, int], dict[str, Any]] = {}
    graph_records: dict[int, dict[str, Any]] = {
        127: {
            "members": len(base_members), "edges": len(base_edges),
            "local_edges": base_counts["local_edges"],
            "external_edges": base_counts["external_edges"],
            "source_bytes": base_counts["source_bytes"],
            "fixture_head": fixture["head"],
        }
    }

    advance_fixture(fixture, transcript, target_members=128)
    m128, e128, c128 = derive_graph(fixture, template)
    doc128, raw128, close128 = materialize_manifest(template, fixture, profile=V1, members=m128, edges=e128, counts=c128)
    input128 = store_profile_input(private, fixture, members_count=128, profile=V1,
                                   document=doc128, raw=raw128, closure_sha=close128)
    profile_inputs[(V1, 128)] = input128
    view128 = prepare_view(input128, private=private, schema_path=schema_path,
                           transcript=transcript, expected_success=True)
    prepared_views[(V1, 128)] = view128
    graph_records[128] = {
        "members": len(m128), "edges": len(e128), "local_edges": c128["local_edges"],
        "external_edges": c128["external_edges"], "source_bytes": c128["source_bytes"],
        "fixture_head": fixture["head"],
    }

    advance_fixture(fixture, transcript, target_members=129)
    m129, e129, c129 = derive_graph(fixture, template)
    doc129_v1, raw129_v1, close129_v1 = materialize_manifest(
        template, fixture, profile=V1, members=m129, edges=e129, counts=c129,
    )
    input129_v1 = store_profile_input(private, fixture, members_count=129, profile=V1,
                                      document=doc129_v1, raw=raw129_v1, closure_sha=close129_v1)
    refusal129_v1 = prepare_view(input129_v1, private=private, schema_path=fixture["repo"] / SCHEMA_MAP_REL,
                                 transcript=transcript, expected_success=False)
    doc129_v2, raw129_v2, close129_v2 = materialize_manifest(
        template, fixture, profile=V2, members=m129, edges=e129, counts=c129,
    )
    input129_v2 = store_profile_input(private, fixture, members_count=129, profile=V2,
                                      document=doc129_v2, raw=raw129_v2, closure_sha=close129_v2)
    profile_inputs[(V2, 129)] = input129_v2
    view129_v2 = prepare_view(input129_v2, private=private, schema_path=fixture["repo"] / SCHEMA_MAP_REL,
                              transcript=transcript, expected_success=True)
    prepared_views[(V2, 129)] = view129_v2
    graph_records[129] = {
        "members": len(m129), "edges": len(e129), "local_edges": c129["local_edges"],
        "external_edges": c129["external_edges"], "source_bytes": c129["source_bytes"],
        "fixture_head": fixture["head"],
    }

    advance_fixture(fixture, transcript, target_members=256)
    m256, e256, c256 = derive_graph(fixture, template)
    doc256, raw256, close256 = materialize_manifest(template, fixture, profile=V2, members=m256, edges=e256, counts=c256)
    input256 = store_profile_input(private, fixture, members_count=256, profile=V2,
                                   document=doc256, raw=raw256, closure_sha=close256)
    profile_inputs[(V2, 256)] = input256
    view256 = prepare_view(input256, private=private, schema_path=fixture["repo"] / SCHEMA_MAP_REL,
                           transcript=transcript, expected_success=True)
    prepared_views[(V2, 256)] = view256
    if len(view256["raw"]) > MAX_VIEW_BYTES:
        raise RuntimeError("production-serialized 256-member view exceeds its unchanged 128 KiB cap")
    graph_records[256] = {
        "members": len(m256), "edges": len(e256), "local_edges": c256["local_edges"],
        "external_edges": c256["external_edges"], "source_bytes": c256["source_bytes"],
        "fixture_head": fixture["head"],
    }

    clone128 = clone_at(fixture, private=private, target_members=128, transcript=transcript)
    clone129 = clone_at(fixture, private=private, target_members=129, transcript=transcript)
    clone256 = clone_at(fixture, private=private, target_members=256, transcript=transcript)
    crystal_binary = runtime / "source_closure_candidate_tree"
    build_env = make_crystal_env(clone256, runtime, "build")
    run_command(
        [str(PIN_CRYSTAL), "build", str(clone256 / CRYSTAL_CLI_REL), "--no-debug", "-o", str(crystal_binary)],
        cwd=clone256,
        env=build_env,
        timeout=MAX_CRYSTAL_CHILD_SECONDS,
        expected_code=0,
        transcript=transcript,
        label="build-pinned-crystal-candidate-cli",
    )
    candidate_cli_identity = file_identity(crystal_binary)

    capture128 = do_capture_and_replay(
        128, private=private, runtime=runtime, binary=crystal_binary, fixture_root=clone128,
        profile_input=input128, view_record=view128, wire=wire, schema=schema,
        schema_sha=schema_sha, transcript=transcript,
    )
    capture129 = do_capture_and_replay(
        129, private=private, runtime=runtime, binary=crystal_binary, fixture_root=clone129,
        profile_input=input129_v2, view_record=view129_v2, wire=wire, schema=schema,
        schema_sha=schema_sha, transcript=transcript,
    )
    capture256 = do_capture_and_replay(
        256, private=private, runtime=runtime, binary=crystal_binary, fixture_root=clone256,
        profile_input=input256, view_record=view256, wire=wire, schema=schema,
        schema_sha=schema_sha, transcript=transcript,
    )

    # The authenticated v2/129 view is a source-profile witness for the nested
    # readers: changing only its nested profile to v1 must reject at 129.
    nested_v1_129_doc = json.loads(view129_v2["raw"].decode("utf-8", "strict"))
    nested_v1_129_doc["view"]["schema"] = V1
    nested_v1_129_raw = wire.canonical_json(nested_v1_129_doc)
    nested_v1_129_path = private / "artifacts" / "views" / "nested-v1-129.json"
    write_exclusive(nested_v1_129_path, nested_v1_129_raw)
    python_nested_v1_129 = expect_wire_rejection(
        wire, nested_v1_129_raw, profile_input=input129_v2, schema_sha=schema_sha,
        expected_text="verified member roster exceeds its profile bound", label="Python nested v1/129",
    )
    nested_v1_129_crystal = crystal_reader_refusal(
        binary=crystal_binary, repo_root=clone129, view_path=nested_v1_129_path,
        raw_view=nested_v1_129_raw, profile_input=input129_v2, schema_sha=schema_sha,
        private=private, runtime=runtime, transcript=transcript, label="nested-v1-129",
    )
    index129_path = Path(capture129["run_directory"]) / "run-index.json"
    index129_raw = read_regular(index129_path, MAX_INDEX_BYTES)
    try:
        wire.validate_run_directory(
            Path(capture129["run_directory"]), expected_index_sha256=sha(index129_raw),
            verified_view=nested_v1_129_doc, schema=schema, repo_root=clone129,
        )
    except Exception as exc:
        if type(exc).__name__ != "CandidateWireError" or "profile bound" not in str(exc):
            raise RuntimeError(f"Python index reader rejected nested v1/129 outside its profile cap: {exc}") from exc
        python_index_v1_129 = {"type": type(exc).__name__, "message": str(exc)}
    else:
        raise RuntimeError("Python run-index reader accepted a nested v1 roster of 129 members")

    mutation_results = mutation_matrix(manifest_module, fixture, doc256, raw256, close256)

    advance_fixture(fixture, transcript, target_members=257)
    m257, e257, c257 = derive_graph(fixture, template)
    doc257, raw257, close257 = materialize_manifest(template, fixture, profile=V2, members=m257, edges=e257, counts=c257)
    input257 = store_profile_input(private, fixture, members_count=257, profile=V2,
                                   document=doc257, raw=raw257, closure_sha=close257)
    refusal257 = prepare_view(input257, private=private, schema_path=fixture["repo"] / SCHEMA_MAP_REL,
                              transcript=transcript, expected_success=False)
    graph_records[257] = {
        "members": len(m257), "edges": len(e257), "local_edges": c257["local_edges"],
        "external_edges": c257["external_edges"], "source_bytes": c257["source_bytes"],
        "fixture_head": fixture["head"],
    }

    payload257 = verified_view_from_document(
        manifest_module, doc257, manifest_sha=input257["manifest_sha256"], closure_sha=close257,
    )
    nested_v2_257_raw = wrap_view(wire, schema, profile_input=input257, view_payload=payload257)
    nested_v2_257_path = private / "artifacts" / "views" / "nested-v2-257.json"
    write_exclusive(nested_v2_257_path, nested_v2_257_raw)
    python_nested_v2_257 = expect_wire_rejection(
        wire, nested_v2_257_raw, profile_input=input257, schema_sha=schema_sha,
        expected_text="verified member roster exceeds its profile bound", label="Python nested v2/257",
    )
    clone257_path = private / "fixtures" / "checkout-257"
    if clone257_path.exists() or clone257_path.is_symlink():
        raise RuntimeError("reserved 257-member clone path was created early")
    run_command(
        [str(GIT), "clone", "--quiet", "--shared", "--no-checkout", str(fixture["repo"]), str(clone257_path)],
        cwd=fixture["repo"], env=GIT_ENV, timeout=60, expected_code=0, transcript=transcript,
        label="clone-fixture-257",
    )
    run_command(
        [str(GIT), "-C", str(clone257_path), "checkout", "--quiet", "--detach", fixture["history"][257]],
        cwd=clone257_path, env=GIT_ENV, timeout=30, expected_code=0, transcript=transcript,
        label="checkout-fixture-257",
    )
    clone257 = clone257_path.resolve(strict=True)
    crystal_nested_v2_257 = crystal_reader_refusal(
        binary=crystal_binary, repo_root=clone257, view_path=nested_v2_257_path,
        raw_view=nested_v2_257_raw, profile_input=input257, schema_sha=schema_sha,
        private=private, runtime=runtime, transcript=transcript, label="nested-v2-257",
    )
    index256_path = Path(capture256["run_directory"]) / "run-index.json"
    index256_raw = read_regular(index256_path, MAX_INDEX_BYTES)
    # The index reader consumes a previously validated wrapper plus the run
    # directory. Production manifest/view preparation has already rejected
    # this 257-member input at the real view cap. Construct a rejection-only
    # nested DTO from the scanned graph, reuse the captured 256 identities,
    # and exercise the index reader's independent profile guard. This
    # synthetic DTO is not authenticated verified-view evidence.
    nested_index_v2_257 = json.loads(view256["raw"].decode("utf-8", "strict"))
    nested_index_v2_257["view"] = payload257
    try:
        wire.validate_run_directory(
            Path(capture256["run_directory"]), expected_index_sha256=sha(index256_raw),
            verified_view=nested_index_v2_257,
            schema=schema, repo_root=clone257,
        )
    except Exception as exc:
        if type(exc).__name__ != "CandidateWireError" or "profile bound" not in str(exc):
            raise RuntimeError(f"Python index reader rejected nested v2/257 outside its profile cap: {exc}") from exc
        python_index_v2_257 = {"type": type(exc).__name__, "message": str(exc)}
    else:
        raise RuntimeError("Python run-index reader accepted a nested v2 roster of 257 members")

    tool_after = git_file_snapshot(REPO, TOOL_RELS, transcript)
    if tool_after != tool_before:
        raise RuntimeError("production capacity tool bytes changed while the fixture was running")
    if file_identity(crystal_binary) != candidate_cli_identity:
        raise RuntimeError("compiled Crystal candidate CLI changed while the fixture was running")
    for relative, identity in baseline_schema_maps.items():
        raw = read_regular(REPO / relative, 256 * 1024)
        if {"bytes": len(raw), "sha256": sha(raw)} != identity:
            raise RuntimeError(f"historical candidate map bytes changed during integration: {relative}")

    for target, record in graph_records.items():
        if record["members"] != target:
            raise RuntimeError(f"fixture graph target {target} produced {record['members']} source rows")
        if record["source_bytes"] > MAX_SOURCE_BYTES_TOTAL or record["edges"] > MAX_EDGES:
            raise RuntimeError(f"fixture graph target {target} crosses an unrelated graph/source cap")
    result = {
        "status": "PASS_REAL_CURRENT_V4_CAPACITY_INTEGRATION",
        "claim_scope": {
            "level": "VERIFIED",
            "source_template": str(TEMPLATE),
            "source_template_sha256": sha(template_raw),
            "template_reported_head": TEMPLATE_SOURCE_HEAD,
            "fixture_source_git_tree": BASELINE_SOURCE_HEAD,
            "actual_checkout_head_at_start": observed_head,
            "actual_checkout_live_127_verified": observed_head == BASELINE_SOURCE_HEAD,
            "current_source_closure_claim": "127-member literal-header graph only when the initial checkout HEAD equals 1ff and its bytes match the authenticated template",
            "capacity_fixture_is_historical": True,
            "parser_or_bootstrap_claim": False,
        },
        "profile_matrix": [
            {"profile": "v1", "members": 128, "manifest": "ACCEPT", "python_view": "ACCEPT", "crystal_capture": "Complete", "index_replay": capture128["strict_replay"]},
            {"profile": "v1", "members": 129, "manifest": "REJECT_PROFILE_CAP", "preparation_refusal": refusal129_v1},
            {"profile": "v2", "members": 129, "manifest": "ACCEPT", "python_view": "ACCEPT", "crystal_capture": "Complete", "index_replay": capture129["strict_replay"]},
            {"profile": "v2", "members": 256, "manifest": "ACCEPT", "python_view": "ACCEPT", "crystal_capture": "Complete", "index_replay": capture256["strict_replay"]},
            {"profile": "v2", "members": 257, "manifest": "REJECT_PROFILE_CAP", "preparation_refusal": refusal257},
        ],
        "nested_profile_adversary": {
            "construction_scope": {
                "v1_129": "A genuine prepared v2/129 view with only its nested profile schema changed to v1.",
                "v2_257": "Synthetic rejection-only DTO from the scanned 257-member graph after production manifest/view preparation rejected it; not authenticated verified-view evidence.",
            },
            "python_view_v1_129": python_nested_v1_129,
            "crystal_view_v1_129": nested_v1_129_crystal,
            "python_index_v1_129": python_index_v1_129,
            "python_view_v2_257": python_nested_v2_257,
            "crystal_view_v2_257": crystal_nested_v2_257,
            "python_index_v2_257": python_index_v2_257,
        },
        "fixture_graphs": graph_records,
        "captures": {"128_v1": capture128, "129_v2": capture129, "256_v2": capture256},
        "mutation_matrix": mutation_results,
        "unchanged_caps": cap_record,
        "historical_schema_maps": baseline_schema_maps,
        "tool_inputs_sha256": tool_before,
        "tool_inputs_sha256_after": tool_after,
        "pinned_crystal": {"path": str(PIN_CRYSTAL), "sha256": PIN_CRYSTAL_SHA256, "binary_bytes": crystal_size},
        "artifacts": {
            "candidate_cli": candidate_cli_identity,
            "view_256": {"path": str(view256["path"]), "bytes": view256["bytes"], "sha256": view256["sha256"]},
            "capture_256": capture256,
            "nested_v1_129": {"path": str(nested_v1_129_path), "bytes": len(nested_v1_129_raw), "sha256": sha(nested_v1_129_raw)},
            "nested_v2_257": {"path": str(nested_v2_257_path), "bytes": len(nested_v2_257_raw), "sha256": sha(nested_v2_257_raw)},
        },
        "transcript": transcript,
        "elapsed_seconds": round(time.monotonic() - started, 6),
    }
    result_raw = canonical(result)
    if len(result_raw) > MAX_RESULT_BYTES:
        raise RuntimeError("bounded private result exceeded its 512 KiB cap")
    result_path = private / "result.json"
    write_exclusive(result_path, result_raw)
    print(json.dumps({
        "status": result["status"],
        "private_root": str(private),
        "profile_matrix": [{"profile": row["profile"], "members": row["members"], "manifest": row["manifest"]} for row in result["profile_matrix"]],
        "view_256_bytes": view256["bytes"],
        "index_256_bytes": capture256["index_bytes"],
        "artifact_files_256": capture256["artifact_files"],
        "result_path": str(result_path),
        "result_sha256": sha(result_raw),
    }, sort_keys=True, separators=(",", ":")))
    return 0


def live_schema_module_live_hash(schema: dict[str, Any], relative: str) -> str:
    row = next((item for item in schema["coverage_sources"] if item["path"] == relative), None)
    if row is None:
        raise RuntimeError(f"current v4 map lacks expected source binding: {relative}")
    return row["sha256"]


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"capacity integration checker failed: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
