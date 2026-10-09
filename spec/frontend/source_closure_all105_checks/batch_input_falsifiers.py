"""Exercise caller-bound current-source and candidate-capture input guards."""

from __future__ import annotations

import copy
from dataclasses import replace
import hashlib
import json
from pathlib import Path
from types import SimpleNamespace
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison import batch_inputs


class BatchInputFalsifierError(AssertionError):
    """A caller-bound all105 input mutation missed its production guard."""


_LEGACY_LINEAGE_PATH = Path(
    "/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-01/manifest06-lineage-check.json"
)
_LEGACY_MANIFEST_PATH = Path(
    "/private/tmp/adamas-v2-source-closure-all105-preparation-20261008-01/static-local-manifest-06.json"
)
_LEGACY_LINEAGE_SHA256 = "6f08096b7b01d567885c2b58d6bde2db85dd35e5e1ab7f7582bd0f901bf5582c"
_LEGACY_MANIFEST_SHA256 = "96378cf2fa7fa1839cac7f43f86103a7ed67405afa52bb74dfb6d08507d1df48"
_LEGACY_CURRENT_HEAD = "4ae2de957551b13882b0beb68295f5a99597580c"
# These cross-links are frozen from the historical manifest06 input roster.
_LEGACY_HISTORICAL_MANIFEST_PATH = Path(
    "/private/tmp/adamas-v2-current-closure-manifest-refresh-20261008-01/static-local-manifest-04.json"
)
_LEGACY_HISTORICAL_MANIFEST_SHA256 = "391665a59af278156ec209ec936fac55a7f2e9cdd7e19964d325ebabcf820e42"
_LEGACY_CLOSURE_SHA256 = "bff6b9fd04739f577132590f51b7a92e02f26de6aca1de55a08b75d5287546c5"
_LEGACY_PRODUCER_HEAD = "30c6020dc4e2ae04b3c4214adda86b69de4ee078"
_LEGACY_CANDIDATE_INDEX_SHA256 = "793060d02e80492a099caa899e14177e2f1a3df91539eee6da38dbf40fd38a62"
_LEGACY_CANDIDATE_RECORD_SHA256 = "5aa5573684e7e1bda3000f8c3172095e7245c0cf9233a48c34050e38ddc65cbb"
_LEGACY_PIN_INDEX_SHA256 = "0d6eb4a6e64e22fc798eb4b2f75813cd0f1e3c31d2296b753a473ec52acd8799"
_LEGACY_PIN_RECORD_SHA256 = "2ac853bf5f671d5a64d75172799f3eb99cab563c464c5f854ea17989cbd46b35"


def _expect_rejection(
    action: Callable[[], Any],
    error_type: type[Exception],
    clue: str,
    label: str,
) -> None:
    try:
        action()
    except error_type as exc:
        if clue not in str(exc):
            raise BatchInputFalsifierError(
                f"{label} failed outside the intended production guard: {exc}"
            ) from exc
        return
    raise BatchInputFalsifierError(f"public all105 input authentication accepted {label}")


def check_public_batch_caller_bindings(binding: Any) -> int:
    """Reject wrong current manifest, current HEAD, and verified-view identities.

    Each control calls the public batch authenticator. The mutations change
    only caller-bound expectations; no captured bytes or digests are rewritten.
    """

    if type(binding) is not batch_inputs.BatchInputBinding:
        raise BatchInputFalsifierError("caller-binding controls require the frozen BatchInputBinding")

    _rows, manifest_module, _schema, wire, _pin = batch_inputs._fixed_modules(binding.repo_root)

    changed_manifest = replace(
        binding,
        current_manifest_sha256=("0" if binding.current_manifest_sha256[0] != "0" else "1")
        + binding.current_manifest_sha256[1:],
    )
    _expect_rejection(
        lambda: batch_inputs.authenticate_batch_inputs(changed_manifest),
        manifest_module.ManifestError,
        "manifest bytes differ from caller-bound manifest digest",
        "wrong current manifest digest",
    )

    changed_head = replace(
        binding,
        current_head=("0" if binding.current_head[0] != "0" else "1") + binding.current_head[1:],
    )
    _expect_rejection(
        lambda: batch_inputs.authenticate_batch_inputs(changed_head),
        manifest_module.ManifestError,
        "manifest HEAD differs from caller-bound HEAD",
        "wrong current source HEAD",
    )

    changed_view = replace(
        binding,
        candidate_view_sha256=("0" if binding.candidate_view_sha256[0] != "0" else "1")
        + binding.candidate_view_sha256[1:],
    )
    _expect_rejection(
        lambda: batch_inputs.authenticate_batch_inputs(changed_view),
        wire.CandidateWireError,
        "verified source view bytes differ from caller-bound digest",
        "wrong candidate verified-view digest",
    )
    return 3


def _lineage_component(binding: Any, raw: bytes, wire: Any) -> None:
    """Call only the lineage component with explicit closure identities.

    This intentionally does not claim a historical end-to-end gate: the
    caller-bound current capture is authenticated separately by the public
    batch input API.
    """

    current_verified = SimpleNamespace(closure_sha256=binding.current_closure_sha256)
    historical_verified = SimpleNamespace(closure_sha256=binding.historical_closure_sha256)
    batch_inputs._validate_lineage(
        binding,
        raw,
        wire,
        current_verified,
        historical_verified,
        binding.candidate_index_sha256,
        binding.pin_capture_binding,
    )


def _encode_lineage(document: dict[str, Any]) -> bytes:
    return json.dumps(
        document,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
        allow_nan=False,
    ).encode("utf-8")


def check_versioned_lineage_contract(binding: Any) -> int:
    """Exercise closed v1/v2 lineage schemas and caller-bound cross-links.

    The real manifest06 files prove only that the legacy v1 component remains
    accepted. The current v2 receipt is checked by its caller-bound digest and
    the public batch authenticator; mutation copies below exercise this one
    lineage component without writing a replacement receipt.
    """

    if type(binding) is not batch_inputs.BatchInputBinding:
        raise BatchInputFalsifierError("lineage controls require the frozen BatchInputBinding")
    _rows, _manifest_module, _schema, wire, _pin = batch_inputs._fixed_modules(binding.repo_root)

    legacy_lineage_raw = batch_inputs._read_absolute_regular(
        _LEGACY_LINEAGE_PATH,
        batch_inputs.MAX_LINEAGE_BYTES,
        "legacy manifest06 lineage fixture",
    )
    legacy_manifest_raw = batch_inputs._read_absolute_regular(
        _LEGACY_MANIFEST_PATH,
        1024 * 1024,
        "legacy manifest06 fixture",
    )
    if hashlib.sha256(legacy_lineage_raw).hexdigest() != _LEGACY_LINEAGE_SHA256:
        raise BatchInputFalsifierError("legacy manifest06 lineage fixture differs from its fixed digest")
    if hashlib.sha256(legacy_manifest_raw).hexdigest() != _LEGACY_MANIFEST_SHA256:
        raise BatchInputFalsifierError("legacy manifest06 bytes differ from their fixed digest")

    legacy_pin_binding = replace(
        binding.pin_capture_binding,
        index_sha256=_LEGACY_PIN_INDEX_SHA256,
        record_sha256=_LEGACY_PIN_RECORD_SHA256,
    )
    legacy_binding = replace(
        binding,
        current_manifest_path=_LEGACY_MANIFEST_PATH,
        current_manifest_sha256=_LEGACY_MANIFEST_SHA256,
        current_closure_sha256=_LEGACY_CLOSURE_SHA256,
        current_head=_LEGACY_CURRENT_HEAD,
        lineage_receipt_path=_LEGACY_LINEAGE_PATH,
        lineage_sha256=_LEGACY_LINEAGE_SHA256,
        historical_manifest_path=_LEGACY_HISTORICAL_MANIFEST_PATH,
        historical_manifest_sha256=_LEGACY_HISTORICAL_MANIFEST_SHA256,
        historical_closure_sha256=_LEGACY_CLOSURE_SHA256,
        historical_head=_LEGACY_PRODUCER_HEAD,
        candidate_index_sha256=_LEGACY_CANDIDATE_INDEX_SHA256,
        candidate_record_sha256=_LEGACY_CANDIDATE_RECORD_SHA256,
        pin_capture_binding=legacy_pin_binding,
    )
    _lineage_component(legacy_binding, legacy_lineage_raw, wire)

    current_raw = batch_inputs._read_absolute_regular(
        binding.lineage_receipt_path,
        batch_inputs.MAX_LINEAGE_BYTES,
        "current lineage receipt for v2 controls",
    )
    if hashlib.sha256(current_raw).hexdigest() != binding.lineage_sha256:
        raise BatchInputFalsifierError("current lineage receipt differs from its caller-bound digest")
    current_doc = wire.parse_json(
        current_raw,
        cap=batch_inputs.MAX_LINEAGE_BYTES,
        label="current lineage receipt for v2 controls",
    )
    if type(current_doc) is not dict or current_doc.get("schema") != batch_inputs.LINEAGE_V2_SCHEMA:
        raise BatchInputFalsifierError("current caller-bound lineage receipt is not the frozen v2 schema")
    _lineage_component(binding, current_raw, wire)

    def changed(mutator: Callable[[dict[str, Any]], None]) -> dict[str, Any]:
        document = copy.deepcopy(current_doc)
        mutator(document)
        return document

    def reject(document: dict[str, Any], clue: str, label: str) -> None:
        _expect_rejection(
            lambda: _lineage_component(binding, _encode_lineage(document), wire),
            batch_inputs.BatchInputError,
            clue,
            label,
        )

    unknown_schema = changed(lambda document: document.__setitem__("schema", "adamas-v2-source-closure-all105-lineage/v3"))
    reject(unknown_schema, "schema/status is unsupported", "unknown lineage schema version")

    mislabeled_v1 = changed(lambda document: document.__setitem__("schema", batch_inputs.LINEAGE_V1_SCHEMA))
    mislabeled_v1["manifest04"] = mislabeled_v1.pop("historical_manifest")
    mislabeled_v1["manifest07"] = mislabeled_v1.pop("current_manifest")
    reject(
        mislabeled_v1,
        "missing=['manifest06'], extra=['manifest07']",
        "manifest07 aliases mislabeled as lineage v1",
    )

    both_alias_families = changed(lambda document: None)
    both_alias_families["manifest04"] = copy.deepcopy(both_alias_families["historical_manifest"])
    both_alias_families["manifest07"] = copy.deepcopy(both_alias_families["current_manifest"])
    reject(
        both_alias_families,
        "extra=['manifest04', 'manifest07']",
        "mixed v1 and v2 manifest aliases",
    )

    missing_historical_alias = changed(lambda document: None)
    missing_historical_alias["manifest04"] = missing_historical_alias.pop("historical_manifest")
    reject(
        missing_historical_alias,
        "missing=['historical_manifest'], extra=['manifest04']",
        "missing stable historical manifest alias",
    )
    missing_current_alias = changed(lambda document: None)
    missing_current_alias["manifest07"] = missing_current_alias.pop("current_manifest")
    reject(
        missing_current_alias,
        "missing=['current_manifest'], extra=['manifest07']",
        "missing stable current manifest alias",
    )

    bool_byte_count = changed(
        lambda document: document["current_manifest"].__setitem__("bytes", True)
    )
    reject(bool_byte_count, "exact positive integer", "boolean current manifest byte count")

    manifest_mutations = (
        ("current_manifest", "path", lambda value: value + ".wrong", "caller-bound identities", "current manifest path"),
        ("current_manifest", "sha256", lambda value: ("0" if value[0] != "0" else "1") + value[1:], "caller-bound identities", "current manifest digest"),
        ("current_manifest", "closure_sha256", lambda value: ("0" if value[0] != "0" else "1") + value[1:], "caller-bound identities", "current manifest closure"),
        ("historical_manifest", "path", lambda value: value + ".wrong", "caller-bound identities", "historical manifest path"),
        ("historical_manifest", "sha256", lambda value: ("0" if value[0] != "0" else "1") + value[1:], "caller-bound identities", "historical manifest digest"),
        ("historical_manifest", "closure_sha256", lambda value: ("0" if value[0] != "0" else "1") + value[1:], "caller-bound identities", "historical manifest closure"),
    )
    for object_key, field, change, clue, label in manifest_mutations:
        document = changed(
            lambda value, object_key=object_key, field=field, change=change: value[object_key].__setitem__(
                field, change(value[object_key][field])
            )
        )
        reject(document, clue, label)

    wrong_head = changed(
        lambda document: document["repository"].__setitem__("current_validation_head", "0" * 40)
    )
    reject(wrong_head, "repository/HEAD identity differs", "wrong lineage current HEAD")
    wrong_pin = changed(
        lambda document: document["pin"].__setitem__("commit", "0" * 40)
    )
    reject(wrong_pin, "Pin identity differs", "wrong lineage Pin identity")
    wrong_index = changed(
        lambda document: document["authenticated_indexes"].__setitem__("candidate_index_sha256", "0" * 64)
    )
    reject(wrong_index, "does not bind the supplied historical indexes", "wrong lineage candidate index")
    wrong_bijection = changed(
        lambda document: document["source_identity_bijection"].__setitem__("pin_index_rows", 104)
    )
    reject(wrong_bijection, "pin_index_rows is not the exact 105-row count", "wrong lineage source bijection count")

    return 18
