#!/usr/bin/env python3
"""Verify ESP32-S31 serial captures and compare matching iperf3 JSON reports."""

import argparse
import json
from pathlib import Path
import re
import statistics
import sys


def require(condition, message):
    if not condition:
        raise ValueError(message)


def serial_result(path, rounds):
    data = path.read_bytes().decode("utf-8", "replace")
    data = re.sub(r"\x1b\[[0-9;]*[A-Za-z]|\x00|\r", "", data)
    for marker in ("s31-smp-loader", "OpenSBI v1.9", "runtime console active",
                   "Secondary CPU 1 init OK", "Enter user space", "~ # "):
        require(marker in data, f"missing boot evidence: {marker}")
    bad = re.search(r"panicked at|ARCEOS_PANIC|SIGILL|SIGBUS|SIGSEGV|user exception:"
                    r"|\[smp\] FAIL|exit with code: [1-9]\d*|^SMP_RC=[1-9]\d*", data, re.M)
    require(not bad, f"failure in capture: {bad.group() if bad else ''}")
    summary = re.search(rf"\[smp\] PASS rounds={rounds} serial_ms=(\d+) parallel_ms=(\d+) "
                        r"speedup=([\d.]+)x checksum=([0-9a-fA-F]{8})", data)
    require(summary, f"no PASS for {rounds} rounds")
    last = rf"\[smp\] {rounds}/{rounds} cpu0_us=\d+ cpu01_us=\d+ atomic=8192 locked=256"
    require(re.search(last, data[:summary.start()]), "missing final atomic/lock counts")
    serial, parallel = map(int, summary.groups()[:2])
    require(parallel > 0 and serial > parallel, "no parallel speedup")
    require(abs(serial / parallel - float(summary[3])) < .011, "inconsistent speedup")
    if rounds == 300:
        require(summary[4] == "20c29d34", "checksum differs from the 300-round reference")
    rest = data[summary.end():]
    require(re.search(r'^SMP_RC=0$', rest, re.M), "missing SMP_RC=0")
    require(re.search(r'^AFTER_SMP$\n.*?(?:~|/) # ', rest, re.M | re.S),
            "no response to the follow-up command")
    return dict(rounds=rounds, serial_ms=serial, parallel_ms=parallel,
                speedup=round(serial / parallel, 3), checksum=summary[4])


def throughput(path, reverse):
    result = json.loads(path.read_text(encoding="utf-8-sig"))
    require("error" not in result, str(result.get("error")))
    start = result["start"]["test_start"]
    for key, expected in dict(protocol="TCP", num_streams=1, blksize=8192, duration=10,
                              reverse=int(reverse), target_bitrate=0, omit=0).items():
        require(start.get(key) == expected, f"{path.name}: expected {key}={expected}")
    require(not start.get("bidir"), "unexpected bidirectional run")
    received = result["end"]["sum_received"]
    require(received["seconds"] >= 9.5 and received["bytes"] > 0, "incomplete run")
    rate = received["bits_per_second"] / 1e6
    require(0 < rate < 1000, "invalid receiver rate")
    return rate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", type=Path, help="one boot with the documented SMP commands")
    parser.add_argument("--rounds", type=int, default=300)
    for direction in ("rx", "tx"):
        parser.add_argument("--" + direction, type=Path, nargs="+",
                            help="iperf3 -J reports, direction relative to the board")
    args = parser.parse_args()
    if not (args.serial or args.rx or args.tx):
        parser.error("supply --serial or --rx/--tx")
    report = {}
    if args.serial:
        report["smp"] = serial_result(args.serial, args.rounds)
    for direction, paths in [("rx", args.rx), ("tx", args.tx)]:
        if not paths:
            continue
        require(len({p.resolve() for p in paths}) == len(paths), "repeated input file")
        samples = [throughput(p, direction == "tx") for p in paths]
        report[direction] = dict(mbps=[round(n, 2) for n in samples],
                                 median_mbps=round(statistics.median(samples), 2))
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError) as error:
        sys.exit(f"FAIL: {error}")
