"""Validate the public API experiment and print its comparison table."""
from collections import defaultdict
import json
import math
from pathlib import Path
from statistics import median
import sys

HERE = Path(__file__).resolve().parent
DESIGNS = {
    "baseline": "Current Durable",
    "paged": "Paged fact index",
    "journal25": "Journal / 25, real API",
    "native25": "Journal / 25, every Runic checkpoint",
    "rolling": "Rolling, compact host",
    "10": "Journal / 10, compact host",
    "25": "Journal / 25, compact host",
}
SHAPES = {
    "serial": "Serial",
    "large": "16 KiB values",
    "join": "Nine branches and join",
    "concurrent": "Three concurrent Actions and join",
}

def rows(path):
    return [json.loads(line) for line in path.read_text().splitlines()]

def p95(values):
    return sorted(values)[math.ceil(len(values) * 0.95) - 1]

def table(path, expected_counts=None):
    groups = defaultdict(list)
    observed = rows(path)
    environments = [r for r in observed if "settings" in r]
    if expected_counts:
        assert {r["mode"] for r in environments} == set(DESIGNS)
        for r in environments:
            assert r["settings"]["fsync"] == "on"
            assert r["settings"]["synchronous_commit"] == "on"
            assert r["settings"]["full_page_writes"] == "on"
    for row in observed:
        if "sample" in row:
            groups[row["mode"], row["shape"]].append(row)
    if expected_counts:
        assert set(groups) == {(m, s) for m in DESIGNS for s in SHAPES}
    table_rows = ["| Design | Flow | Runs | Start p95 ms | Start WAL KiB | SQL writes | Resume after 99 p95 ms | Resume reads | Result reads | Rows before cleanup | Cleanup WAL KiB |",
                  "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for mode, name in DESIGNS.items():
        for shape, shape_name in SHAPES.items():
            data = groups.get((mode,shape),[])
            if not data:
                continue
            actual = sorted(r["sample"] for r in data)
            assert actual == list(range(1,len(data)+1))
            if expected_counts:
                assert len(data) == (5 if mode=="native25" else expected_counts[shape])
            def metric(phase, key, reduce=median):
                return reduce([r[phase][key] for r in data])
            table_rows.append(
                f"| {name} | {shape_name} | {len(data)} | {metric('start','us',p95)/1000:,.1f} | "
                f"{metric('start','wal')/1024:,.0f} | {metric('start','writes'):g} | "
                f"{metric('recovery99','us',p95)/1000:.1f} | {metric('recovery99','reads'):g} | "
                f"{metric('result','reads'):g} | {median(r['rows'] for r in data):g} | "
                f"{metric('cleanup','wal')/1024:.1f} |")
    return "\n".join(table_rows)

def check_evidence(checks, layout, negative):
    def select(check, mode):
        return [r for r in checks if r.get("check")==check and r["mode"]==mode]
    for mode, passed in [("baseline",9),("journal25",7)]:
        assert select("upstream_operation_contracts",mode)[0]["passed"] == passed
        assert select("upstream_public_api_contracts",mode)[0]["passed"] == (10 if mode=="baseline" else 9)
        faults = select("stopped_on_checkpoint_error", mode)
        for r in faults:
            assert r["executed"] == r["action"]
            if r["fault"] == "after":
                assert "08007" in r["code"] and "indeterminate" in r["code"]
        vm = select("fresh_vm_resume", mode)
        points = ["after"] if mode=="baseline" else ["before","after"]
        assert {(r['action'],r['fault']) for r in vm} == {(i,f) for i in [50,51] for f in points}
        for r in vm:
            assert r['first'] == r['action'] + int(r['fault']=="after")
            assert r['last']==100 and r['effects']==[3,50,90]
        contention = select("independent_vm_ownership",mode)[0]
        assert contention["contended"] == ("busy" if mode=="journal25" else "duplicate_entry")
        assert contention["takeover"] == "completed"
    for check in ["deadline_during_committed_checkpoint","terminal_api_after_journal_reclamation",
                  "legacy_ref_refused_without_reexecution","idempotent_start_resume_signal"]:
        assert len(select(check,"journal25"))==1
    stale = select("old_writer_after_lease_disconnect","journal25")[0]
    assert stale["old_writer"]=="rejected_stale_checkpoint"
    assert stale["revision_before"]==stale["revision_after"]
    stale_control = next(r for r in negative if "old_writer" in r)
    assert stale_control["old_writer"]=="advanced_to_action_2"
    assert stale_control["revision_after"]>stale_control["revision_before"]
    assert {r["shape"] for r in layout} == set(SHAPES)
    for data in layout:
        for phase in ["after_99","final"]:
            r=data[phase]
            assert r["ordered"] and r["snapshots"]==list(range(25,r["completed"]+1,25))

if __name__ == "__main__":
    paths = [arg for arg in sys.argv[1:] if arg != "--verify"]
    path = Path(paths[0]) if paths else HERE/"comparison.ndjson"
    if "--verify" in sys.argv:
        check_evidence(rows(HERE/"checks.ndjson"), rows(HERE/"layout.ndjson"),rows(HERE/"unfenced.ndjson"))
        counts = {s:5 if s=="concurrent" else 20 for s in SHAPES}
    else:
        counts = None
    print(table(path,counts))
