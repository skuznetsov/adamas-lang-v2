"""Rank source statements by native scheduler dispatch count in JSON Lines profiles."""

import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path


def count(value):
    if type(value) is not int or not 0 <= value < 1 << 64:
        raise ValueError("expected a uint64 counter")
    return value


def summarize(source, records):
    digest = sha256(source).hexdigest()
    lines = ["<synthetic>"] + source.decode("utf-8").replace("\r\n", "\n").replace("\r", "\n").split("\n")
    totals = Counter()
    visits = Counter()
    layout = None
    for raw in records:
        report = json.loads(raw)
        if not isinstance(report, dict) or report.get("schema") != 1:
            raise ValueError("expected a scheduler profile with schema 1")
        if report.get("source_sha256") != digest:
            raise ValueError("profile does not match the source bytes")
        if count(report["saturated"]):
            raise ValueError("saturated profile cannot provide exact counts")
        steps = count(report["dispatches"])
        fused = count(report.get("fused_steps", 0))
        if fused and fused >= steps:
            raise ValueError("a fused step requires an initial dispatch")
        fields = ("quantum_steps", "quantum_batches", "max_quantum")
        if any(key in report for key in fields):
            if not all(key in report for key in fields):
                raise ValueError("incomplete quantum counters")
            turns, batches, largest = (count(report[key]) for key in fields)
            if turns or batches or largest:
                if not (2 <= largest <= 256 and 0 < batches and
                        2 * largest + 4 * (batches - 1) <= turns <= min(fused, 4 * largest * batches)):
                    raise ValueError("inconsistent quantum counters")
            totals["quantum_steps"] += turns
            totals["quantum_batches"] += batches
            totals["max_quantum"] = max(totals["max_quantum"], largest)
        reactor = ("reactor_creates", "reactor_closes", "reactor_updates", "reactor_waits",
                   "reactor_events", "reactor_fallbacks")
        if any(key in report for key in reactor):
            if not all(key in report for key in reactor):
                raise ValueError("incomplete reactor counters")
            values = [count(report[key]) for key in reactor]
            creates, closes, updates, waits, events, fallbacks = values
            if (closes > creates or waits > count(report["poll_calls"]) or events > 128 * waits or
                    fallbacks > min(1, closes) or ((waits or fallbacks) and not updates) or
                    (updates and not creates)):
                raise ValueError("inconsistent reactor counters")
            totals.update(dict(zip(reactor, values)))
        totals["fused_steps"] += fused
        totals["scheduler_entries"] += steps - fused
        sites = report["sites"]
        if not isinstance(sites, list) or not sites:
            raise ValueError("missing scheduler sites")
        observed = 0
        mapping = []
        for site in sites:
            if not isinstance(site, list) or len(site) != 2:
                raise ValueError("expected a line and a count per site")
            line, hits = map(count, site)
            if line >= len(lines):
                raise ValueError("site outside source")
            mapping.append(line)
            visits[line] += hits
            observed += hits
        if observed != steps:
            raise ValueError("site counts do not sum to dispatches")
        current = (report["export"], mapping)
        if layout is not None and current != layout:
            raise ValueError("mixed exports or dispatcher layouts")
        layout = current
        totals["runs"] += 1
        for key in ("dispatches", "read_calls", "read_bytes", "read_retries", "write_calls",
                    "write_bytes", "poll_slots", "admission_polls", "poll_calls", "blocking_polls"):
            totals[key] += count(report[key])
    if not layout:
        raise ValueError("empty scheduler profile")
    return totals, [(line, hits, lines[line].strip()) for line, hits in visits.most_common() if hits]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="original .adm source")
    parser.add_argument("profile", type=Path, help="one JSON record per invocation")
    args = parser.parse_args()
    try:
        with args.profile.open(encoding="utf-8") as records:
            totals, rows = summarize(args.source.read_bytes(), records)
    except (OSError, KeyError, ValueError) as exc:
        parser.error(str(exc))
    print("  ".join(f"{key}={value}" for key, value in totals.items()))
    print("  Dispatches    Share    Line   Statement")
    for line, hits, statement in rows:
        print(f"{hits:12}   {hits / totals['dispatches']:6.1%}  {line:6}   {statement}")


if __name__ == "__main__":
    main()
