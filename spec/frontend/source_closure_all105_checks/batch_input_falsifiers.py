"""Exercise caller-bound current-source and candidate-capture input guards."""

from __future__ import annotations

from dataclasses import replace
from typing import Any, Callable

from tools.candidate.source_closure_ast_comparison import batch_inputs


class BatchInputFalsifierError(AssertionError):
    """A caller-bound all105 input mutation missed its production guard."""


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
