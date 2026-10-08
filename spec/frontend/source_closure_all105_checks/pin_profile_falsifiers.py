"""Directly falsify the authenticated Pin artifact parser-profile policy.

This is deliberately a narrow artifact-policy control. The caller first
authenticates the immutable Pin capture through ``authenticate_pin_capture``;
each mutant is then a one-artifact copy with a repaired local size/SHA binding
passed to the production artifact-envelope validator. The enclosing capture
chain is not replayed for these three controls.
"""

from __future__ import annotations

from copy import deepcopy
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import tempfile
from typing import Any

from tools.candidate.source_closure_ast_comparison import pin_capture


class PinProfileFalsifierError(AssertionError):
    """A repaired-digest Pin profile mutation escaped its production guard."""


def check_pin_profile_mutations(capture: Any, row_ref: Any) -> int:
    """Require bool and bool-as-int profile mutations to hit the profile guard.

    ``capture`` and ``row_ref`` must come from the public authenticated Pin
    loader. No Pin tree is copied into or passed to the candidate normalizer.
    """

    if type(capture) is not pin_capture.PinCapture:
        raise PinProfileFalsifierError("profile falsifier requires an authenticated PinCapture")
    expected = capture._expectations.get(row_ref.key)
    if expected is None or capture.rows_by_key.get(row_ref.key) != row_ref:
        raise PinProfileFalsifierError("profile falsifier row is not from the authenticated capture")
    if expected.artifact_path is None or expected.artifact_sha256 is None:
        raise PinProfileFalsifierError("profile falsifier requires an available authenticated artifact")

    original_raw = pin_capture._read_beneath(
        capture._binding.run_dir.parent,
        expected.artifact_path,
        pin_capture.MAX_ARTIFACT_BYTES_EACH,
        "Pin profile falsifier source artifact",
    )
    if (
        len(original_raw) != expected.artifact_bytes
        or hashlib.sha256(original_raw).hexdigest() != expected.artifact_sha256
    ):
        raise PinProfileFalsifierError("profile falsifier source artifact no longer matches its authenticated row")
    try:
        original = pin_capture._parse_json(
            original_raw,
            cap=pin_capture.MAX_ARTIFACT_BYTES_EACH,
            label="authenticated Pin profile falsifier artifact",
        )
    except Exception as exc:
        raise PinProfileFalsifierError(f"authenticated Pin artifact could not be decoded: {exc}") from exc

    profile = original.get("parser_configuration") if type(original) is dict else None
    if type(profile) is not dict:
        raise PinProfileFalsifierError("authenticated Pin artifact lacks parser_configuration")

    checked = 0
    for field in ("wants_doc", "typechecking", "macro_expansion"):
        if type(profile.get(field)) is not bool or profile[field] is not False:
            raise PinProfileFalsifierError(f"authenticated Pin profile does not bind {field}=false")
        for replacement in (True, 0):
            changed = json.loads(json.dumps(original))
            changed["parser_configuration"][field] = replacement
            mutated_raw = pin_capture._canonical_json(changed)
            if mutated_raw == original_raw:
                raise PinProfileFalsifierError(f"{field} mutation did not change artifact bytes")

            with tempfile.TemporaryDirectory(prefix="adamas-pin-profile-") as temporary:
                root = Path(temporary)
                (root / "run").mkdir()
                destination = root / expected.artifact_path
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(mutated_raw)
                copied_binding = replace(capture._binding, run_dir=root / "run")
                copied_expectation = replace(
                    expected,
                    artifact_bytes=len(mutated_raw),
                    artifact_sha256=hashlib.sha256(mutated_raw).hexdigest(),
                )
                try:
                    pin_capture._validate_artifact_envelope(
                        copied_binding,
                        copied_expectation,
                        capture._schema,
                        capture._effective,
                        capture._issue_type,
                    )
                except pin_capture.PinCaptureError as exc:
                    diagnostic = str(exc).lower()
                    if field not in diagnostic or "exact false boolean" not in diagnostic:
                        raise PinProfileFalsifierError(
                            f"{field}={replacement!r} mutation failed outside the exact profile policy guard: {exc}"
                        ) from exc
                else:
                    raise PinProfileFalsifierError(f"repaired-digest {field}={replacement!r} mutation was accepted")
            checked += 1

    return checked


def check_pin_schema_drift_is_rejected(capture: Any) -> int:
    """Require public capture authentication to reject a changed supplied schema."""

    if type(capture) is not pin_capture.PinCapture:
        raise PinProfileFalsifierError("schema drift control requires an authenticated PinCapture")
    changed_schema = deepcopy(capture._schema)
    changed_schema["version"] += 1
    source_keys = tuple(row.key for row in capture.rows)
    try:
        pin_capture.authenticate_pin_capture(capture._binding, source_keys, changed_schema)
    except pin_capture.PinCaptureError as exc:
        if "supplied Pin schema differs" not in str(exc):
            raise PinProfileFalsifierError(f"changed Pin schema failed at the wrong binding guard: {exc}") from exc
        return 1
    raise PinProfileFalsifierError("public Pin capture authentication accepted a schema object that differs from bound bytes")
