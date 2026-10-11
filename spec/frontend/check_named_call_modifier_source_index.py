#!/usr/bin/env python3
"""Source-only falsifiers for postfix scope accounting.

This narrow checker exercises the Python byte index, not authenticated capture,
candidate-tree ownership, or Pin parity.
"""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
from typing import Any, Callable


ROOT = Path(__file__).resolve().parents[2]
GUARD_PATH = ROOT / "tools/candidate/source_closure_candidate_tree/named_call_arguments_validation.py"


class CheckError(AssertionError):
    pass


def load_guard() -> Any:
    spec = importlib.util.spec_from_file_location("named_call_modifier_guard_under_test", GUARD_PATH)
    if spec is None or spec.loader is None:
        raise CheckError(f"cannot load named-call source guard: {GUARD_PATH}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


guard = load_guard()


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def indexed(label: str, source: bytes) -> Any:
    try:
        return guard._SourceIndex(source)
    except ValueError as exc:
        raise CheckError(f"{label}: valid source index refused: {exc}") from exc


def expect_incomplete(label: str, source: bytes) -> None:
    try:
        guard._SourceIndex(source)
    except ValueError:
        return
    raise CheckError(f"{label}: missing structural end was accepted")


def no_named_facts(label: str, source: bytes) -> None:
    index = indexed(label, source)
    require(not index.occurrences, f"{label}: unexpected named-call source fact")


def named_receiver_fact(label: str, source: bytes) -> None:
    index = indexed(label, source)
    require(len(index.calls) == 1, f"{label}: expected one named receiver Call")
    call = index.calls[0]
    require(call.form == "ReceiverParenthesized", f"{label}: wrong call form {call.form!r}")
    require(call.name == "run", f"{label}: wrong call name {call.name!r}")
    require(len(index.occurrences) == 1, f"{label}: expected one named-key occurrence")
    occurrence_call, argument, argument_index, order_index = index.occurrences[0]
    require(occurrence_call is call, f"{label}: occurrence has the wrong nearest Call")
    require(argument.key == "key", f"{label}: wrong named key {argument.key!r}")
    require(argument_index == 0 and order_index == 0,
            f"{label}: unexpected named argument position/order {argument_index}/{order_index}")


def main() -> None:
    no_named_facts(
        "bare-next-if",
        b"def f\n  while ready\n    next if item\n  end\nend\n",
    )
    no_named_facts(
        "bare-break-if",
        b"def f\n  while ready\n    break if item\n  end\nend\n",
    )
    no_named_facts(
        "bare-next-unless",
        b"def f\n  while ready\n    next unless item\n  end\nend\n",
    )
    no_named_facts(
        "bare-break-unless",
        b"def f\n  while ready\n    break unless item\n  end\nend\n",
    )

    named_receiver_fact(
        "next-if-preserves-following-call-fact",
        b"def f\n  while ready\n    next if item\n  end\n  receiver.run(key: 1)\nend\n",
    )
    named_receiver_fact(
        "real-block-if-remains-a-scope",
        b"def f\n  while ready\n    if item\n      next\n    end\n    receiver.run(key: 1)\n  end\nend\n",
    )
    named_receiver_fact(
        "line-start-if-after-next-remains-a-scope",
        b"def f\n  while ready\n    next\n    if item\n      item\n    end\n  end\n  receiver.run(key: 1)\nend\n",
    )
    newline_value_index = indexed(
        "line-start-if-unless-after-false-remain-scopes",
        b"def f\n  false\n  if ready\n    receiver.run(inside_if: 1)\n  end\n"
        b"  false\n  unless ready\n    receiver.run(inside_unless: 2)\n  end\n"
        b"  receiver.run(after: 3)\nend\n",
    )
    require(
        [fact[1].key for fact in newline_value_index.occurrences]
        == ["inside_if", "inside_unless", "after"],
        "line-start-if-unless-after-false-remain-scopes: wrong named-key order or ownership",
    )
    no_named_facts(
        "valued-break-postfix-remains-complete",
        b"def f\n  while ready\n    break 4 if true\n  end\nend\n",
    )
    expect_incomplete(
        "missing-method-end",
        b"def f\n  while ready\n    next if item\n  end\n",
    )

    print("PASS named-call modifier source-index: 10 pre-existing controls")

    # These are source-index controls. true/false/nil are admitted by the
    # current method-expression parser; self is intentionally checked only as
    # a source token because Adamas does not admit it as a value expression.
    expression_scope_failures: list[str] = []
    for value in (b"true", b"false", b"nil", b"self"):
        for modifier in (b"if", b"unless"):
            label = f"expression-value-{value.decode()}-{modifier.decode()}"
            source = b"def f\n  return " + value + b" " + modifier + b" ready\nend\n"
            try:
                index = guard._SourceIndex(source)
            except ValueError as exc:
                if str(exc) != "named-call method body boundary is ambiguous":
                    raise CheckError(f"{label}: unexpected source-index refusal: {exc}") from exc
                expression_scope_failures.append(label)
                continue
            require(not index.occurrences, f"{label}: unexpected named-call source fact")

    real_source = (ROOT / "src/adamas_v2/frontend/decimal_uint64_literal.cr").read_bytes()
    try:
        real_index = guard._SourceIndex(real_source)
    except ValueError as exc:
        if str(exc) != "named-call method body boundary is ambiguous":
            raise CheckError(f"decimal-uint64-real-source: unexpected refusal: {exc}") from exc
        expression_scope_failures.append("decimal-uint64-real-source")
    else:
        require(not real_index.occurrences,
                "decimal-uint64-real-source: unexpected named-call occurrence")

    if expression_scope_failures:
        print("RED named-call expression-ending keyword scopes: " + ",".join(expression_scope_failures))
        raise CheckError("source index did not close expression-ending keyword controls")

    print("PASS named-call modifier source-index: 19 controls")


if __name__ == "__main__":
    main()
