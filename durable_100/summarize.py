"""Summarize the independent observations in a durable_100 NDJSON run."""
import json
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path

def p95(values):
    return sorted(values)[math.ceil(0.95 * len(values)) - 1]

def summary(path):
    groups = defaultdict(list)
    for line in path.read_text().splitlines():
        item = json.loads(line)
        if "sample" in item:
            groups[item["mode"], item["shape"]].append(item)
    print("| Design | Flow | n | Start p95 ms | Start WAL KiB | Recovery 99 p95 ms | Recovery reads | Result reads | Rows at finish | Cleanup SQL writes | Cleanup WAL KiB |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    designs = {"current": "Current Jido", "paged": "32-entry pages", "rolling": "Rolling",
               "10": "Append / 10", "25": "Append / 25"}
    shapes = {"serial": "Serial", "large": "16 KiB values", "join": "Nine chains + join", "concurrent": "Concurrent join"}
    ordered = sorted(groups, key=lambda key: (list(designs).index(key[0]), list(shapes).index(key[1])))
    for mode, shape in ordered:
        rows = groups[mode, shape]
        def metric(phase, field, stat=statistics.median):
            return stat([r[phase][field] for r in rows])
        assert len({r["sample"] for r in rows}) == len(rows)
        print(f"| {designs[mode]} | {shapes[shape]} | {len(rows)} | {metric('start','us',p95)/1000:.1f} | "
              f"{metric('start','wal')/1024:,.0f} | {metric('recovery99','us',p95)/1000:.1f} | "
              f"{metric('recovery99','reads'):g} | {metric('result','reads'):g} | "
              f"{statistics.median(r['rows'] for r in rows):g} | "
              f"{metric('cleanup','writes'):g} | {metric('cleanup','wal')/1024:,.1f} |")

if __name__ == "__main__":
    summary(Path(sys.argv[1]))

