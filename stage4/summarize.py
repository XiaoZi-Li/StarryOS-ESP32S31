"""Check the machine-readable evidence from cases.py independently of its exit code."""
import json
import re
import statistics
import sys
from pathlib import Path


def metrics(line):
    return dict(re.findall(r"([a-z0-9_]+)=([^ ]+)", line, re.I))


def check(file, expected):
    seen = set()
    results = {1: [], 2: [], 3: []}
    hashes, peaks, lag, checked = [], [], [], 0
    for row in (json.loads(s) for s in Path(file).read_text(encoding="utf8").splitlines()):
        assert row["op"] == "test" and row["ok"] and row["round"] not in seen, row
        seen.add(row["round"])
        lines = row["data"]
        assert "VOICE test PASS rc=0" in lines and "END=0" in lines
        phases = [metrics(line) for line in lines if line.startswith("S31 mode=")]
        assert [p["mode"] for p in phases] == ["3", "1", "2"]
        for phase in phases:
            mode = int(phase["mode"])
            assert phase["id"] == "8311" and phase["code"] == phase["rc"] == "0"
            rx, tx = [int(v, 16) for v in phase["dma"].split("/")]
            assert not (rx & 0xfc or tx & 0x74 or int(phase["i2s"], 16) & 12)
            assert (int(phase["rx"]), int(phase["tx"])) == {1: (80, 0), 2: (0, 80), 3: (40, 41)}[mode]
            us = int(phase["us"])
            target = {1: 2200000, 2: 2000000, 3: 1025000}[mode]
            assert target-30000 <= us <= target+80000
            results[mode].append(us)
        wire, = [metrics(x) for x in lines if x.startswith("WIRE ")]
        mic, = [metrics(x) for x in lines if x.startswith("MIC ")]
        assert int(wire["checked"]) == 15200 and int(wire["mismatches"]) == 0
        assert int(mic["samples"]) == 32000 and int(mic["bytes"]) == 64000
        assert int(mic["changes"]) >= 3200 and int(mic["var"]) > 0 and int(mic["clip"]) <= 320
        checked += int(wire["checked"])
        lag.append(int(wire["lag"]))
        hashes.append(mic["hash"])
        peaks.append(int(mic["peak"]))
    assert seen == set(range(1, expected+1))
    assert len(set(hashes)) == expected, "identical microphone captures"
    def bounds(xs):
        return [min(xs), statistics.median(xs), max(xs)]
    return dict(rounds=len(seen), capture_us_with_200ms_settle=bounds(results[1]),
                playback_us=bounds(results[2]), loop_us_with_25ms_tail=bounds(results[3]),
                compared=checked, mismatches=0, mic_peaks=bounds(peaks),
                unique_captures=len(set(hashes)), wire_lag_samples=sorted(set(lag)))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    print(json.dumps({Path(f).stem: check(f, int(sys.argv[1])) for f in sys.argv[2:]}, indent=2))
