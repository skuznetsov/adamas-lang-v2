"""Compare two structurally validated Pin AST graphs without erasing identity.

The caller is responsible for authenticating each enclosing artifact and its
source binding. This module compares only the graph member after the existing
Pin wire checker validates it against the exact versioned schema.
"""

from __future__ import annotations

from dataclasses import dataclass
import importlib.util
from pathlib import Path
from typing import Any, TypeAlias


ROOT = Path(__file__).resolve().parents[3]
PIN_CHECKER_PATH = ROOT / "tools/oracle/check_source_closure_full_ast_pin.py"
EXPECTED_SCHEMA_SHA256 = "feae9121410ddd2a414db15d1c5006f8868ee27ead9e2389fc9a2b6cb746e00d"


@dataclass(frozen=True)
class Equal:
    """The rooted graphs match, including their reachable identity relation."""

    object_pairs: int


@dataclass(frozen=True)
class Mismatch:
    """Both graphs are valid, but their rooted structures differ."""

    path: str
    reason: str


@dataclass(frozen=True)
class ProjectionUnsupported:
    """At least one graph is malformed or outside the closed wire schema."""

    path: str
    reason: str


ComparisonResult: TypeAlias = Equal | Mismatch | ProjectionUnsupported


def _load_checker() -> Any:
    spec = importlib.util.spec_from_file_location("_adamas_pin_full_ast_checker", PIN_CHECKER_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError("could not load the Pin AST wire checker")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class PinWireComparator:
    """Compare validated Pin-format trees while preserving graph identity.

    JSON numeric object IDs are transport coordinates, so a consistent full
    renumbering is equal. A bidirectional mapping makes aliasing observable:
    one shared node cannot compare equal to two duplicated objects.
    """

    def __init__(self) -> None:
        self._checker: Any | None = None
        self._schema: dict[str, Any] | None = None
        self._effective: dict[str, list[dict[str, Any]]] | None = None
        self._load_failure: str | None = None
        try:
            self._checker = _load_checker()
            schema, raw_schema = self._checker.read_schema()
            if self._checker.sha256(raw_schema) != EXPECTED_SCHEMA_SHA256:
                raise ValueError("Pin full-AST schema digest is not the reviewed wire version")
            self._checker.SCHEMA = schema
            self._schema = schema
            self._effective = self._checker.effective_fields(schema)
        except Exception as error:
            self._load_failure = f"schema/checker unavailable: {type(error).__name__}: {error}"

    def compare(self, left: Any, right: Any) -> ComparisonResult:
        if self._load_failure is not None:
            return ProjectionUnsupported("schema", self._load_failure)
        assert self._checker is not None and self._schema is not None and self._effective is not None

        for side, tree in (("left", left), ("right", right)):
            try:
                self._checker.SCHEMA = self._schema
                self._checker.validate_wire(tree, self._schema, self._effective)
            except Exception as error:
                return ProjectionUnsupported(side, f"{type(error).__name__}: {error}")

        traversal = _IdentityTraversal(left, right)
        mismatch = traversal.compare_value(left["root"], right["root"], "root")
        if mismatch is not None:
            return mismatch
        return Equal(len(traversal.left_to_right))


def compare_graphs(left: Any, right: Any) -> ComparisonResult:
    """Validate and compare graph members under the reviewed Pin wire schema."""

    return PinWireComparator().compare(left, right)


class _IdentityTraversal:
    def __init__(self, left: dict[str, Any], right: dict[str, Any]) -> None:
        self.left_rows = left["objects"]
        self.right_rows = right["objects"]
        self.left_to_right: dict[int, int] = {}
        self.right_to_left: dict[int, int] = {}
        self.scheduled_pairs: set[tuple[int, int]] = set()

    def compare_value(self, left: Any, right: Any, path: str) -> Mismatch | None:
        # Each frame is either a value comparison or a newly discovered object
        # pair. Pushing children in reverse order preserves deterministic DFS
        # and the same first-mismatch path without depending on Python recursion.
        work: list[tuple[str, Any, Any, str]] = [("value", left, right, path)]
        while work:
            frame_kind, left_value, right_value, current_path = work.pop()
            if frame_kind == "object":
                mismatch = self._compare_object_header(left_value, right_value, current_path)
                if mismatch is not None:
                    return mismatch
                left_fields = left_value["fields"]
                right_fields = right_value["fields"]
                if len(left_fields) != len(right_fields):
                    return Mismatch(current_path + ".$fields", "getter count differs")
                children: list[tuple[str, Any, Any, str]] = []
                for index, (left_field, right_field) in enumerate(zip(left_fields, right_fields, strict=True)):
                    if left_field["name"] != right_field["name"]:
                        return Mismatch(
                            f"{current_path}.$fields[{index}]",
                            f"getter order differs ({left_field['name']!r} vs {right_field['name']!r})",
                        )
                    field_path = current_path + "." + left_field["name"]
                    children.append(("value", left_field["value"], right_field["value"], field_path))
                work.extend(reversed(children))
                continue

            left_is_ref = isinstance(left_value, dict) and "$ref" in left_value
            right_is_ref = isinstance(right_value, dict) and "$ref" in right_value
            if left_is_ref or right_is_ref:
                if not (left_is_ref and right_is_ref):
                    return Mismatch(current_path, "reference shape differs")
                if left_value["kind"] != right_value["kind"]:
                    return Mismatch(
                        current_path + ".$kind",
                        f"identity kind differs ({left_value['kind']!r} vs {right_value['kind']!r})",
                    )
                if left_value["type"] != right_value["type"]:
                    return Mismatch(
                        current_path + ".$type",
                        f"node type differs ({left_value['type']!r} vs {right_value['type']!r})",
                    )

                left_id = left_value["$ref"]
                right_id = right_value["$ref"]
                if left_id in self.left_to_right and self.left_to_right[left_id] != right_id:
                    mapped_right = self.left_to_right[left_id]
                    return Mismatch(
                        current_path,
                        f"left identity {left_id} aliases distinct right identities {mapped_right} and {right_id}",
                    )
                if right_id in self.right_to_left and self.right_to_left[right_id] != left_id:
                    mapped_left = self.right_to_left[right_id]
                    return Mismatch(
                        current_path,
                        f"right identity {right_id} aliases distinct left identities {mapped_left} and {left_id}",
                    )

                pair = (left_id, right_id)
                if pair not in self.scheduled_pairs:
                    self.left_to_right[left_id] = right_id
                    self.right_to_left[right_id] = left_id
                    self.scheduled_pairs.add(pair)
                    work.append(("object", self.left_rows[left_id], self.right_rows[right_id], current_path))
                continue

            if type(left_value) is not type(right_value):
                return Mismatch(
                    current_path,
                    f"value type differs ({type(left_value).__name__} vs {type(right_value).__name__})",
                )

            if isinstance(left_value, dict):
                left_keys = set(left_value)
                right_keys = set(right_value)
                if left_keys != right_keys:
                    return Mismatch(current_path, f"record keys differ ({sorted(left_keys)} vs {sorted(right_keys)})")
                for key in reversed(sorted(left_keys)):
                    work.append(("value", left_value[key], right_value[key], f"{current_path}.{key}"))
                continue

            if isinstance(left_value, list):
                if len(left_value) != len(right_value):
                    return Mismatch(
                        current_path,
                        f"ordered sequence length differs ({len(left_value)} vs {len(right_value)})",
                    )
                for index in range(len(left_value) - 1, -1, -1):
                    work.append((
                        "value",
                        left_value[index],
                        right_value[index],
                        f"{current_path}[{index}]",
                    ))
                continue

            if left_value != right_value:
                return Mismatch(current_path, f"scalar differs ({left_value!r} vs {right_value!r})")
        return None

    @staticmethod
    def _compare_object_header(left: dict[str, Any], right: dict[str, Any], path: str) -> Mismatch | None:
        if left["identity_kind"] != right["identity_kind"]:
            return Mismatch(path + ".$identity_kind", "object identity kind differs")
        if left["type"] != right["type"]:
            return Mismatch(path + ".$type", f"node type differs ({left['type']!r} vs {right['type']!r})")
        return None
