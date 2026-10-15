#!/usr/bin/env python3
"""Falsify the closed v5 schema loader using isolated source-tree mutants."""
import ast
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile


SCHEMA_SOURCE = "tools/candidate/source_closure_candidate_schema_v5.py"
SCHEMA_MAP = "tools/candidate/source_closure_candidate_schema_v5.json"


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def load_module(source: Path, schema: Path):
    source_bytes = source.read_bytes()
    ast.parse(source_bytes.decode("utf-8", "strict"), filename=str(source))
    json.loads(schema.read_text(encoding="utf-8"))
    spec = importlib.util.spec_from_file_location("candidate_schema_v5_under_test", source)
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load private draft module")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def frozen_paths(module):
    return [
        "tools/candidate/source_closure_candidate_schema.py",
        "tools/candidate/source_closure_candidate_schema_v1.json",
        "tools/candidate/source_closure_candidate_schema_v2.json",
        "tools/candidate/source_closure_candidate_schema_v3.json",
        "tools/candidate/source_closure_candidate_schema_v4.json",
        *sorted(module.EXPECTED_SOURCE_BINDINGS),
    ]


def snapshot(repo: Path, paths):
    rows = {}
    for relative in paths:
        data = (repo / relative).read_bytes()
        rows[relative] = {"bytes": len(data), "sha256": digest(data)}
    return rows


def copy_minimal_repo(module, repo: Path, schema: Path, destination: Path):
    destination.mkdir(parents=True)
    for relative in module.EXPECTED_SOURCE_BINDINGS:
        source = repo / relative
        target = destination / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    map_path = destination / module.SCHEMA_MAP
    map_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(schema, map_path)
    return map_path


def read_doc(map_path):
    return json.loads(map_path.read_text(encoding="utf-8"))


def write_doc(map_path, doc):
    map_path.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def run():
    parser = argparse.ArgumentParser(description="Falsify the closed v5 schema loader against isolated source trees.")
    parser.add_argument("--repo-root", required=True, type=Path, help="repository supplying the independently bound source files")
    parser.add_argument("--implementation-root", required=True, type=Path, help="tree containing the v5 loader and schema map under test")
    args = parser.parse_args()
    repo = args.repo_root.resolve(strict=True)
    implementation = args.implementation_root.resolve(strict=True)
    source = implementation / SCHEMA_SOURCE
    schema = implementation / SCHEMA_MAP
    module = load_module(source, schema)
    before = snapshot(repo, frozen_paths(module))
    with tempfile.TemporaryDirectory(prefix="candidate-schema-v5-loader-") as temporary:
        scratch = Path(temporary)
        cases = scratch / "cases"
        cases.mkdir()
        base_repo = scratch / "minimal-repo"
        base_map = copy_minimal_repo(module, repo, schema, base_repo)
        result = {"positive": None, "coverage_reader_boundary": None, "refusals": [], "failures": []}

        try:
            doc, raw = module.load_verified_schema_binding(base_repo.resolve(strict=True))
            map_bytes = base_map.read_bytes()
            syntax_kinds = doc.get("enum_domains", {}).get("SyntaxNodeKind")
            source_rows = doc.get("coverage_sources")
            source_paths = [row.get("path") for row in source_rows] if isinstance(source_rows, list) else None
            parser_source_bytes = len((base_repo / "src/adamas_v2/frontend/parser.cr").read_bytes())
            if (
                doc.get("schema_id") != module.SCHEMA_ID
                or type(doc.get("version")) is not int
                or doc.get("version") != 5
                or raw != digest(map_bytes)
                or syntax_kinds != module.EXPECTED_ENUM_DOMAINS["SyntaxNodeKind"]
                or not isinstance(syntax_kinds, list)
                or len(syntax_kinds) != 82
                or syntax_kinds[77:82] != ["BeginRescue", "RescueArm", "RescueTypeList", "RangeLiteral", "TupleLiteral"]
                or doc.get("coverage", {}).get("enum_domains") != doc.get("enum_domains")
                or len(module.EXPECTED_SOURCE_BINDINGS) != 74
                or not isinstance(source_paths, list)
                or len(source_paths) != 74
                or "src/adamas_v2/frontend/character_literal_shape_validator.cr" not in source_paths
                or "src/adamas_v2/frontend/named_call_arguments_call_block_owner_validator.cr" not in source_paths
                or "src/adamas_v2/frontend/begin_rescue_ownership_validator.cr" not in source_paths
                or "src/adamas_v2/frontend/begin_rescue_body_parser.cr" not in source_paths
                or "src/adamas_v2/frontend/named_call_arguments_interpolation_inventory.cr" not in source_paths
                or "src/adamas_v2/frontend/exclusive_index_range_parser.cr" not in source_paths
                or "src/adamas_v2/frontend/exclusive_index_range_ownership_validator.cr" not in source_paths
                or "src/adamas_v2/frontend/function_definition_parser.cr" not in source_paths
                or "src/adamas_v2/frontend/return_while_ownership_validator.cr" not in source_paths
                or "src/adamas_v2/frontend/constant_member_parser.cr" not in source_paths
                or "src/adamas_v2/frontend/tuple_literal_parser.cr" not in source_paths
                or "src/adamas_v2/frontend/tuple_literal_validator.cr" not in source_paths
                or set(source_paths) != set(module.EXPECTED_SOURCE_BINDINGS)
                or parser_source_bytes > module.MAX_COVERAGE_SOURCE_BYTES_EACH
                or doc.get("capture_limits", {}).get("source_bytes_per_member") != module.MAX_SOURCE_BYTES_EACH
            ):
                result["failures"].append({"case": "positive", "reason": "identity, closed domain, or exact map digest mismatch"})
            else:
                result["positive"] = {
                    "schema_id": doc["schema_id"],
                    "version": doc["version"],
                    "map_sha256": raw,
                    "parser_source_bytes": parser_source_bytes,
                    "coverage_source_cap": module.MAX_COVERAGE_SOURCE_BYTES_EACH,
                    "captured_member_cap": module.MAX_SOURCE_BYTES_EACH,
                }
        except Exception as exc:
            result["failures"].append({"case": "positive", "unexpected_type": type(exc).__name__, "message": str(exc)})

        # The extraction preview binds parser.cr at 61,066 bytes and
        # function_definition_parser.cr at 8,444 bytes. Both fit
        # below the unchanged 65,536-byte member cap; this coverage reader still
        # enforces its separate 131,072-byte source cap and does not capture members.
        # Probe the bounded coverage reader with a smaller roster source padded
        # in this private tree to exactly one byte over the member cap.
        coverage_boundary_root = cases / "coverage_reader_boundary" / "repo"
        coverage_boundary_path = coverage_boundary_root / "src/adamas_v2/frontend/syntax_node.cr"
        coverage_boundary_path.parent.mkdir(parents=True)
        boundary_source = (repo / "src/adamas_v2/frontend/syntax_node.cr").read_bytes()
        boundary_bytes = module.MAX_SOURCE_BYTES_EACH + 1
        if len(boundary_source) > boundary_bytes:
            result["failures"].append({
                "case": "coverage_reader_boundary",
                "reason": "selected coverage source exceeds the 65,537-byte reader boundary",
                "source_bytes": len(boundary_source),
                "boundary_bytes": boundary_bytes,
            })
        else:
            coverage_boundary_data = boundary_source + b" " * (boundary_bytes - len(boundary_source))
            coverage_boundary_path.write_bytes(coverage_boundary_data)
            try:
                observed = module._read_source_beneath(
                    coverage_boundary_root.resolve(strict=True),
                    "src/adamas_v2/frontend/syntax_node.cr",
                )
                observed_digest = digest(observed)
                expected_digest = digest(coverage_boundary_data)
                if observed != coverage_boundary_data or observed_digest != expected_digest:
                    result["failures"].append({
                        "case": "coverage_reader_boundary",
                        "reason": "bounded coverage reader did not preserve the exact 65,537-byte source copy",
                        "expected_bytes": boundary_bytes,
                        "observed_bytes": len(observed),
                        "expected_sha256": expected_digest,
                        "observed_sha256": observed_digest,
                    })
                else:
                    result["coverage_reader_boundary"] = {
                        "bytes": len(observed),
                        "sha256": observed_digest,
                        "path": "src/adamas_v2/frontend/syntax_node.cr",
                    }
            except Exception as exc:
                result["failures"].append({
                    "case": "coverage_reader_boundary",
                    "unexpected_type": type(exc).__name__,
                    "message": str(exc),
                })

        def observe_refusal(name, call, require_no_source_reads=False):
            reads = []
            original_reader = module._read_source_beneath
            def counted_reader(root, relative):
                reads.append(relative)
                return original_reader(root, relative)
            module._read_source_beneath = counted_reader
            try:
                call()
            except module.CandidateSchemaV5Error as exc:
                if require_no_source_reads and reads:
                    result["failures"].append({"case": name, "reason": "source files were read before roster rejection", "reads": reads})
                else:
                    result["refusals"].append({"case": name, "error": str(exc), "source_reads": len(reads)})
            except Exception as exc:
                result["failures"].append({"case": name, "unexpected_type": type(exc).__name__, "message": str(exc)})
            else:
                result["failures"].append({"case": name, "reason": "mutant unexpectedly accepted"})
            finally:
                module._read_source_beneath = original_reader

        def refusal(name, mutate, require_no_source_reads=False):
            case_root = cases / name / "repo"
            case_root.parent.mkdir(parents=True)
            shutil.copytree(base_repo, case_root)
            map_path = case_root / module.SCHEMA_MAP
            mutate(case_root, map_path)
            observe_refusal(
                name,
                lambda: module.load_verified_schema_binding(case_root.resolve(strict=True)),
                require_no_source_reads,
            )

        def mutate_doc(fn):
            def apply(_root, map_path):
                doc = read_doc(map_path)
                fn(doc)
                write_doc(map_path, doc)
            return apply

        def set_v4(doc):
            doc["schema_id"] = "adamas-v2-candidate-syntax-graph/v4"
            doc["version"] = 4

        refusal("v4_identity", mutate_doc(set_v4))
        refusal("malformed_schema_id", mutate_doc(lambda doc: doc.__setitem__("schema_id", [])))
        refusal("type_alias_domain", mutate_doc(lambda doc: (doc["enum_domains"]["SyntaxNodeKind"].append("TypeAlias"), doc["coverage"]["enum_domains"]["SyntaxNodeKind"].append("TypeAlias"))))
        refusal("getter_missing_row", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"].pop()))
        refusal("getter_extra_field", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"][0].__setitem__("slot", 0)))
        refusal("getter_unhashable_wire_name", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"][0].__setitem__("wire_name", [])))
        refusal("getter_missing_crystal_type", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"][0].pop("crystal_type")))
        refusal("getter_nontext_crystal_type", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"][0].__setitem__("crystal_type", 7)))
        refusal("getter_unhashable_nullability", mutate_doc(lambda doc: doc["coverage"]["getter_inventory"][0].__setitem__("nullability", [])))
        refusal("transport_missing_field", mutate_doc(lambda doc: doc["coverage"]["transport_identity"].pop("encoding")))
        refusal("transport_extra_field", mutate_doc(lambda doc: doc["coverage"]["transport_identity"].__setitem__("slot", 1)))
        refusal("transport_unhashable_wire_name", mutate_doc(lambda doc: doc["coverage"]["transport_identity"].__setitem__("wire_name", [])))
        refusal("transport_nontext_type", mutate_doc(lambda doc: doc["coverage"]["transport_identity"].__setitem__("crystal_type", 1)))
        refusal("nested_payload_bad_fields", mutate_doc(lambda doc: doc["coverage"]["nested_payloads"]["integer_literal"].__setitem__("fields", 3)))
        refusal("parse_contract_bad_citations", mutate_doc(lambda doc: doc["parse_result"].__setitem__("citations", {})))
        refusal("tree_contract_bad_prose_type", mutate_doc(lambda doc: doc["tree_contract"].__setitem__("topology", None)))
        refusal("unknown_root_field", mutate_doc(lambda doc: doc.__setitem__("future", True)))
        refusal("boolean_version", mutate_doc(lambda doc: doc.__setitem__("version", True)))
        refusal("boolean_capture_cap", mutate_doc(lambda doc: doc["capture_limits"].__setitem__("members", True)))
        refusal("malformed_source_path", mutate_doc(lambda doc: doc["coverage_sources"][0].__setitem__("path", [])))
        refusal("duplicate_source_path", mutate_doc(lambda doc: doc["coverage_sources"][0].__setitem__("path", doc["coverage_sources"][1]["path"])))
        refusal(
            "nul_source_path_before_reads",
            mutate_doc(lambda doc: doc["coverage_sources"][0].__setitem__("path", doc["coverage_sources"][0]["path"] + "\x00")),
            require_no_source_reads=True,
        )
        refusal(
            "unknown_source_path_before_reads",
            mutate_doc(lambda doc: doc["coverage_sources"][0].__setitem__("path", "src/adamas_v2/frontend/not_in_bound_roster.cr")),
            require_no_source_reads=True,
        )

        def duplicate_json_key(_root, map_path):
            raw = map_path.read_bytes()
            marker = b'  "version": 5\n}'
            if raw.count(marker) != 1:
                raise RuntimeError("version marker is not unique in private map")
            map_path.write_bytes(raw.replace(marker, b'  "version": 5,\n  "version": 5\n}', 1))
        refusal("duplicate_json_key", duplicate_json_key)

        def coherent_source_drift(root, map_path):
            doc = read_doc(map_path)
            relative = doc["coverage_sources"][0]["path"]
            target = root / relative
            changed = target.read_bytes() + b"# private source mutation\n"
            target.write_bytes(changed)
            row = next(row for row in doc["coverage_sources"] if row["path"] == relative)
            row["sha256"] = digest(changed)
            write_doc(map_path, doc)
        refusal("coherent_source_hash_forgery", coherent_source_drift)

        def symlink_source(root, _map_path):
            target = root / "src/adamas_v2/frontend/syntax_node.cr"
            replacement = root / "src/adamas_v2/frontend/node_ref.cr"
            target.unlink()
            target.symlink_to(replacement)
        refusal("symlink_source", symlink_source)

        def nonregular_source(root, _map_path):
            target = root / "src/adamas_v2/frontend/syntax_node.cr"
            target.unlink()
            target.mkdir()
        refusal("nonregular_source", nonregular_source)

        def source_over_cap(root, _map_path):
            target = root / "src/adamas_v2/frontend/parser.cr"
            original = target.read_bytes()
            target.write_bytes(original + b" " * (module.MAX_COVERAGE_SOURCE_BYTES_EACH + 1 - len(original)))
        refusal("source_over_per_file_cap", source_over_cap)
        source_over_cap_refusal = next(
            (row for row in result["refusals"] if row.get("case") == "source_over_per_file_cap"),
            None,
        )
        if source_over_cap_refusal is None or source_over_cap_refusal.get("error") != (
            "src/adamas_v2/frontend/parser.cr is not a regular file within its 131072 byte cap"
        ):
            result["failures"].append({
                "case": "source_over_per_file_cap",
                "reason": "over-cap source did not fail at the exact coverage-reader per-file bound",
            })

        def aggregate_over_cap(root, map_path):
            doc = read_doc(map_path)
            for row in doc["coverage_sources"]:
                target = root / row["path"]
                original = target.read_bytes()
                if len(original) > module.MAX_COVERAGE_SOURCE_BYTES_EACH - 1:
                    raise RuntimeError("source too large to isolate aggregate-cap falsifier")
                changed = original + b" " * (module.MAX_COVERAGE_SOURCE_BYTES_EACH - 1 - len(original))
                target.write_bytes(changed)
                row["sha256"] = digest(changed)
            write_doc(map_path, doc)
        refusal("aggregate_source_cap", aggregate_over_cap)

        def map_over_cap(_root, map_path):
            map_path.write_bytes(map_path.read_bytes() + b" " * (module.MAX_SCHEMA_BYTES + 1))
        refusal("map_over_cap", map_over_cap)

        def symlink_map(root, map_path):
            target = map_path.with_name("map-copy.json")
            shutil.copyfile(map_path, target)
            map_path.unlink()
            map_path.symlink_to(target)
        refusal("symlink_map", symlink_map)

        alias = cases / "noncanonical_root" / "alias"
        alias.parent.mkdir(parents=True)
        alias.symlink_to(base_repo, target_is_directory=True)
        observe_refusal("noncanonical_root", lambda: module.load_verified_schema_binding(alias))

        missing_root = cases / "missing-root"
        observe_refusal("missing_root", lambda: module.load_verified_schema_binding(missing_root))

        broken_root = cases / "broken-root"
        broken_root.symlink_to(cases / "absent-root-target", target_is_directory=True)
        observe_refusal("broken_root_symlink", lambda: module.load_verified_schema_binding(broken_root))

        nul_map_path = base_map.with_name(base_map.name + "\x00")
        observe_refusal("nul_map_name", lambda: module.load_verified_schema_binding(base_repo.resolve(strict=True), nul_map_path))

    after = snapshot(repo, frozen_paths(module))
    result["frozen_existing_inputs"] = {
        "file_count": len(before),
        "identical": before == after,
    }
    result["summary"] = {
        "positive_calls": 1 if result["positive"] else 0,
        "parser_source_bytes": result["positive"]["parser_source_bytes"] if result["positive"] else None,
        "coverage_reader_boundary_bytes": result["coverage_reader_boundary"]["bytes"] if result["coverage_reader_boundary"] else None,
        "coverage_reader_boundary_sha256": result["coverage_reader_boundary"]["sha256"] if result["coverage_reader_boundary"] else None,
        "coverage_source_cap": result["positive"]["coverage_source_cap"] if result["positive"] else None,
        "captured_member_cap": result["positive"]["captured_member_cap"] if result["positive"] else None,
        "typed_refusals": len(result["refusals"]),
        "unexpected_or_accepted": len(result["failures"]),
        "frozen_existing_inputs": result["frozen_existing_inputs"]["identical"],
        "loader_source_sha256": digest(source.read_bytes()),
        "schema_map_sha256": digest(schema.read_bytes()),
        "test_script_sha256": digest(Path(__file__).read_bytes()),
    }
    print(json.dumps(result["summary"], sort_keys=True))
    if (
        result["failures"]
        or not result["frozen_existing_inputs"]["identical"]
        or len(result["refusals"]) != 35
        or result["coverage_reader_boundary"] is None
        or result["coverage_reader_boundary"]["bytes"] != module.MAX_SOURCE_BYTES_EACH + 1
    ):
        print(json.dumps({"failures": result["failures"], "refusals": len(result["refusals"])}, sort_keys=True), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(run())
