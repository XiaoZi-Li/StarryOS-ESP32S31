#!/usr/bin/env python3
"""Repeat board HTTP + CGI + SSH checks and retain only summary fields.

The board should already be running its own services. No configuration,
boot or serial action is performed. Use an independently verified host key.
"""
from argparse import ArgumentParser
import ipaddress
import json
from pathlib import Path
import statistics
import subprocess
import time
from urllib.request import ProxyHandler, build_opener


def ensure(condition, reason):
    if not condition:
        raise ValueError(reason)


def get(opener, url, timeout):
    with opener.open(url, timeout=timeout) as response:
        ensure(response.status == 200 and response.geturl() == url, "unexpected HTTP response")
        data = response.read(65537)
        ensure(len(data) <= 65536, "oversized HTTP response")
        return data


def read_status(opener, base, timeout):
    body = get(opener, base + "/cgi-bin/status", timeout)
    info = json.loads(body)
    fields = ("uptime", "free_pages", "procs", "faults", "page_ins", "page_outs",
              "rx_packets", "tx_packets", "irq", "polls")
    for key in fields:
        ensure(type(info[key]) in (int, float) and info[key] >= 0, "invalid " + key)
    return {k: info[k] for k in fields}


def check_ssh(args):
    command = [
        "ssh", "-T", "-4", "-F", "none", "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=yes", "-o", "IdentitiesOnly=yes",
        "-o", "ConnectTimeout=15", "-o", "UserKnownHostsFile=" + str(args.known_hosts),
        "-i", str(args.key), "root@" + str(args.ip),
        "echo SSH_OK && uname -a && ps && echo SSH_DONE",
    ]
    result = subprocess.run(command, capture_output=True, timeout=args.timeout, check=False)
    ensure(result.returncode == 0, f"SSH exit {result.returncode}")
    output = result.stdout.decode(errors="replace")
    ensure("Linux starry" in output and "riscv32" in output, "missing board uname")
    ensure("PID" in output and "COMMAND" in output, "missing process listing")
    ensure({"SSH_OK", "SSH_DONE"} <= set(output.splitlines()), "incomplete SSH command")


def measure(args, opener):
    base = "http://" + str(args.ip)
    start = time.monotonic()
    page = get(opener, base + "/", args.timeout)
    ensure(b"StarryOS" in page and b"cgi-bin/status" in page, "not the status page")
    first = read_status(opener, base, args.timeout)
    t1 = time.monotonic()
    check_ssh(args)
    t2 = time.monotonic()
    last = read_status(opener, base, args.timeout)
    ensure(last["uptime"] > first["uptime"], "stale sample or reboot")
    diff = {k: (int(last[k])-int(first[k])) & 0xffffffff for k in
            ("irq", "rx_packets", "tx_packets", "page_ins", "page_outs", "faults")}
    ensure(all(diff[k] > 0 for k in ("irq", "rx_packets", "tx_packets")), "no live traffic")
    return dict(http_bytes=len(page), ssh_seconds=round(t2-t1, 3),
                elapsed_seconds=round(time.monotonic()-start, 3),
                sampled_free_pages=[first["free_pages"], last["free_pages"]], delta=diff)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--ip", type=ipaddress.IPv4Address, default="192.168.1.51")
    parser.add_argument("--key", type=Path, required=True)
    parser.add_argument("--known-hosts", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--timeout", type=float, default=35)
    parser.add_argument("--interval", type=float, default=4)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if not args.key.is_file() or not args.known_hosts.is_file():
        parser.error("supply local key and verified known_hosts files")
    if args.rounds < 1 or args.timeout <= 0 or args.interval < 0:
        parser.error("invalid test length")
    opener = build_opener(ProxyHandler({}))
    samples = []
    with args.out.open("x", encoding="utf-8") as report:
        for number in range(1, args.rounds + 1):
            try:
                sample = measure(args, opener)
            except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
                # Do not copy shell output, local key paths or credentials to the report.
                label = str(error) if type(error) is ValueError else type(error).__name__
                report.write(json.dumps(dict(round=number, ok=False, reason=label)) + "\n")
                print(f"FAIL round {number}: {label}")
                return 1
            samples.append(sample["ssh_seconds"])
            report.write(json.dumps(dict(round=number, ok=True, **sample)) + "\n")
            report.flush()
            if number < args.rounds:
                time.sleep(args.interval)
    print(f"PASS {len(samples)} rounds, median SSH {statistics.median(samples):.3f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
