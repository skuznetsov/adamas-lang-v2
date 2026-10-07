#!/usr/bin/env python3
"""Falsifiers for the isolated source-root Require-prefix projection."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
NORMALIZER_PATH = ROOT / "tools/candidate/source_span_pin_normalizer.py"
SCHEMA = "source-root-require-prefix-v1"


class CheckError(ValueError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def load_normalizer() -> Any:
    name = "_source_span_root_require_normalizer"
    spec = importlib.util.spec_from_file_location(name, NORMALIZER_PATH)
    if spec is None or spec.loader is None:
        raise CheckError("cannot load the source-span normalizer")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def raw_node(ref: int, kind: str, span: tuple[int, int], children: list[dict[str, Any]] | None = None, **extra: Any) -> dict[str, Any]:
    return {
        "ref": ref,
        "kind": kind,
        "span": list(span),
        "path_is_absolute": False,
        "is_struct": False,
        "is_abstract": False,
        "children": list(children or []),
        **extra,
    }


def tree_for(
    source: bytes,
    *,
    require_position: str = "leading",
    value: str = "./x",
    source_value: str | None = None,
    bad_span: bool = False,
    require_keyword: bytes = b"require",
    require_gap: bytes = b" ",
) -> dict[str, Any]:
    module_text = b"module M\nend"
    require_text = require_keyword + require_gap + b'"' + (source_value or value).encode("utf-8") + b'"'
    if require_position == "leading":
        source = require_text + b"\n" + module_text + b"\n"
        req_start = 0
        module_start = len(require_text) + 1
        root_children: list[dict[str, Any]]
    elif require_position == "trailing":
        source = module_text + b"\n" + require_text + b"\n"
        module_start = 0
        req_start = len(module_text) + 1
    elif require_position == "nested":
        source = b"module M\n  require \"./x\"\nend\n"
        module_start = 0
        req_start = source.index(b"require")
    elif require_position == "none":
        source = module_text + b"\n"
        module_start = 0
        req_start = -1
    else:
        raise CheckError(f"unknown test layout: {require_position}")

    module_end = source.index(b"end", module_start) + 3
    path_start = source.index(b"M", module_start)
    path = raw_node(3, "Path", (path_start, path_start + 1), [
        raw_node(4, "PathSegment", (path_start, path_start + 1), name="M")
    ])
    if require_position == "nested":
        req_end = req_start + len(require_text)
        required = raw_node(6, "Require", (req_start, req_end), value=value)
        nominal_body = raw_node(5, "NominalBody", (req_start, req_end), [required])
    else:
        nominal_body = raw_node(5, "NominalBody", (path_start + 1, module_end - 3))
    module = raw_node(
        2, "ModuleDef", (module_start, module_end), [path, nominal_body],
        end_span=[module_end - 3, module_end],
    )
    if req_start >= 0 and require_position != "nested":
        req_end = req_start + len(require_text) - (1 if bad_span else 0)
        required = raw_node(0, "Require", (req_start, req_end), value=value)
        root_children = [required, module] if require_position == "leading" else [module, required]
    else:
        root_children = [module]
    root_start = root_children[0]["span"][0]
    root_end = root_children[-1]["span"][1]
    root = raw_node(1, "Expressions", (root_start, root_end), root_children)
    return {"source": source, "root": root}


def positive_projection(normalizer: Any, *, position: str = "leading", value: str = "./x", bad_span: bool = False,
                        source_override: bytes | None = None, require_keyword: bytes = b"require",
                        require_gap: bytes = b" ", source_value: str | None = None) -> dict[str, Any]:
    sample = tree_for(
        b"", require_position=position, value=value, source_value=source_value, bad_span=bad_span,
        require_keyword=require_keyword, require_gap=require_gap,
    )
    source = source_override if source_override is not None else sample["source"]
    return normalizer.SourceSpanProjector(
        source,
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        source_root_require_prefix_schema=SCHEMA,
    ).project(sample["root"])


def expect_projection_error(normalizer: Any, label: str, action: Callable[[], Any]) -> None:
    try:
        action()
    except normalizer.ProjectionError:
        return
    raise CheckError(f"{label}: expected ProjectionError")


def main() -> int:
    normalizer = load_normalizer()
    sample = tree_for(b"", require_position="leading")

    # The new selector is an exact opt-in, never a change to the historical path.
    expect_projection_error(
        normalizer,
        "default root Require refusal",
        lambda: normalizer.SourceSpanProjector(
            sample["source"], def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2"
        ).project(sample["root"]),
    )
    normalizer.validate_fixture_profile(
        "source-span",
        def_field_schema="call-block-full-ast-v1",
        ast_field_schema="generic-types-v2",
        property_schema=None,
        source_root_require_prefix_schema=SCHEMA,
    )
    projected = positive_projection(normalizer)
    require(projected["candidate_refs_seen"] == 6, "positive projection must consume all six candidate refs")
    require(projected["ast"]["kind"] == "Crystal::Expressions", "root must remain the full top-level Expressions node")
    first = projected["ast"]["children"][0]["node"]
    require(first["kind"] == "Crystal::Require" and first["fields"] == {"string": "./x"}, "leading Require value/order was not projected")
    require(
        first["location"]["line"] == 1
        and first["location"]["column"] == 1
        and first["location"]["byte_offset"] == 0
        and first["end_location"]["line"] == 1
        and first["end_location"]["column"] == len(b'require "./x"')
        and first["end_location"]["byte_offset"] == len(b'require "./x"') - 1,
        "Pin Require keyword start and inclusive source end location must be preserved",
    )
    for horizontal_gap in (b"  ", b"\t"):
        spaced = positive_projection(normalizer, require_gap=horizontal_gap)
        require(
            spaced["ast"]["children"][0]["node"]["fields"] == {"string": "./x"},
            "same-line horizontal gap after Require must preserve the parsed path",
        )

    # A selected selector still requires a nonempty direct leading prefix.
    expect_projection_error(normalizer, "nominal-only source with selector", lambda: positive_projection(normalizer, position="none"))
    expect_projection_error(normalizer, "Require after nominal declaration", lambda: positive_projection(normalizer, position="trailing"))
    expect_projection_error(normalizer, "nested Require", lambda: positive_projection(normalizer, position="nested"))
    expect_projection_error(
        normalizer,
        "Require value/source mismatch",
        lambda: positive_projection(normalizer, value="./other", source_value="./x"),
    )
    expect_projection_error(normalizer, "Require span/source mismatch", lambda: positive_projection(normalizer, bad_span=True))
    expect_projection_error(normalizer, "source bytes mismatch", lambda: positive_projection(normalizer, source_override=b"require \"./y\"\nmodule M\nend\n"))
    expect_projection_error(
        normalizer,
        "Require identifier extension",
        lambda: positive_projection(normalizer, require_keyword=b"requires"),
    )
    expect_projection_error(
        normalizer,
        "newline between Require keyword and string",
        lambda: positive_projection(normalizer, require_gap=b"\n"),
    )

    bad_ref_tree = tree_for(b"", require_position="leading")["root"]
    bad_ref_tree["children"][0]["ref"] = bad_ref_tree["children"][1]["ref"]
    expect_projection_error(
        normalizer,
        "duplicate candidate ref",
        lambda: normalizer.SourceSpanProjector(
            sample["source"], def_field_schema="call-block-full-ast-v1", ast_field_schema="generic-types-v2",
            source_root_require_prefix_schema=SCHEMA,
        ).project(bad_ref_tree),
    )

    for selector, value in (
        ("block_parameter_schema", "call-block-params-v1"),
        ("index_read_schema", "index-read-v1"),
        ("index_write_schema", "index-write-v1"),
        ("property_schema", "property-nominal-v1"),
    ):
        def validate_combination(selector: str = selector, value: str = value) -> None:
            kwargs: dict[str, Any] = {
                "profile": "source-span", "def_field_schema": "call-block-full-ast-v1",
                "ast_field_schema": "generic-types-v2", "property_schema": None,
                "source_root_require_prefix_schema": SCHEMA,
            }
            kwargs[selector] = value
            normalizer.validate_fixture_profile(**kwargs)
        expect_projection_error(normalizer, f"selector composition with {selector}", validate_combination)

    print("source-root Require-prefix checker passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
