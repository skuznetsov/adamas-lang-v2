"""Run each planner in a fresh process. Emit one JSON record per point."""

import argparse
import json
import random
import subprocess
from pathlib import Path


# Sample both sides of the observed budget cliffs. Always use the policy
# reported by the executable, since future planners can move these cliffs.
BOUNDARIES = {"chain": (26, 51), "fragmented": (20, 59), "striped": (16, 66)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("planner", type=Path)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--repeats", type=int, default=4)
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("--repeats must be positive")

    points = []
    for family, (old, new) in BOUNDARIES.items():
        for groups in sorted({1, 4, 8, 16, old, old + 1, 32, 48, new, new + 1, 96}):
            runners = [("planner", args.planner)]
            if args.baseline and groups <= old + 1:
                runners.append(("baseline", args.baseline))
            points.append((family, groups, runners))

    order = random.Random(4096)
    policies = {}
    layouts = {}
    for repeat in range(args.repeats):
        order.shuffle(points)
        for family, groups, runners in points:
            for label, binary in (reversed(runners) if repeat % 2 else runners):
                raw = subprocess.check_output([binary.resolve(), family, str(groups)])
                record = json.loads(raw)
                if (record["family"], record["groups"]) != (family, groups):
                    raise ValueError("planner returned a different workload")
                policy = record["policy"]
                if policies.setdefault((label, family, groups), policy) != policy:
                    raise ValueError(f"unstable policy for {label} {family} {groups}")
                # Across a budget boundary the revisions can legitimately
                # choose different policies. Compare like with like only.
                key = (family, groups, policy)
                if layouts.setdefault(key, record["layout_sha256"]) != record["layout_sha256"]:
                    raise ValueError(f"layout changed for {key}")
                print(json.dumps(dict(record, runner=label, repeat=repeat)), flush=True)


if __name__ == "__main__":
    main()
