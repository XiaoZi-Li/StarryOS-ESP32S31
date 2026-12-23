#!/usr/bin/env python3
"""Run or check the 30 BusyBox cases from the board's Linux comparison.

Only --port opens a serial port. Save raw captures locally; the JSON summary
contains verdicts, not serial text. Each command waits for its own prompt.
"""
import argparse
import json
from pathlib import Path
import re
import sys
import time


CASES = json.loads(Path(__file__).with_suffix(".json").read_text(encoding="utf8"))
PROMPT = re.compile(r"(?m)^(?:~|/[^\n ]*) # ")
FAULT = re.compile(r"panicked at|ARCEOS_PANIC|SIGILL|SIGSEGV|SIGBUS|user exception:"
                   r"|filesystem allocation failed|memory allocation of \d+ bytes failed")
UNAVAILABLE = re.compile(r"(?:not found|No such file or directory|applet not found)", re.I)
# Compare observable results, not echo text, kernel internals, exact PIDs or RAM totals.
RULES = (
    r"^Linux$", r"\bbin\b.*\bproc\b.*\btmp\b", r"<title>StarryOS",
    r"^hello$", r"^/tmp/d1$", r"^SAME$", r"\bc\.txt\b", r"^GONE$",
    r"^a\nb\nc$", r"^b$", r"^\s*3\s+/tmp/s\.txt$", r"(?i:<!DOCTYPE html>)",
    r"^RC_NONZERO$", r"^FALSE_RC$", r"^TRUE_OK$", r"^value=42$",
    r"^item\nitem\nitem$", r"\bPID\b.*\bCOMMAND\b.*\b(?:init|sh)\b",
    r"^Mem:\s+[1-9][0-9]*.*^Swap:", r"^MemTotal:\s+[1-9][0-9]*.*^MemFree:",
    r"^Linux .*riscv32", r"^\s*[1-9]\d+\s*$", r"^ABC$",
    r"\b\d\d:\d\d:\d\d\b", r"^d8e8fca2dc0f896fd7cb4cb0031ba249\s+-",
    r"^\s*1\s*$", r"^/tmp$", r"^1\n2\n3\n4\n5$", r"^42$", r"^b$",
)
if len(CASES) != len(RULES):
    raise ValueError("test and rule counts differ")


def clean(data):
    text = data.decode("utf8", "replace")
    text = re.sub(r"\x1b\[[0-9;]*[A-Za-z]|\x00|\r", "", text)
    return re.sub(r"\[\s*\d+\.\d+\s+\d+[^]\n]*\][^\n]*\n", "", text)


def evaluate(data):
    text = clean(data)
    result = {"pass": [], "unavailable": [], "fail": [], "incomplete": []}
    pos = 0
    for idx, (command, pattern) in enumerate(zip(CASES, RULES), 1):
        tag = command.split(";", 1)[0].removeprefix("echo ")
        marker = re.search(r"^" + re.escape(tag) + r"[ \t]*\n", text[pos:], re.M)
        if marker is None:
            result["incomplete"].append(idx)
            continue
        pos += marker.end()
        remaining = text[pos:]
        prompt = PROMPT.search(remaining)
        boundary = re.search(r"^(?:=== TX |--- sending: |@@T\d\d-)", remaining, re.M)
        if not prompt or (boundary and boundary.start() < prompt.start()):
            result["incomplete"].append(idx)
            continue
        output = remaining[:prompt.start()].strip()
        if UNAVAILABLE.search(output):
            key = "unavailable"
        elif re.search(pattern, output, re.M | re.S):
            key = "pass"
        else:
            key = "fail"
        result[key].append(idx)
        pos += prompt.end()
    result["fault"] = bool(FAULT.search(data.decode("utf8", "replace")))
    result["end"] = bool(re.search(r"^@@END\n", text[pos:], re.M))
    return result


def capture(port, dest, seconds):
    import serial
    with dest.open("xb") as log, serial.Serial(port=None, baudrate=115200, timeout=.07) as uart:
        uart.port = port
        uart.dtr = uart.rts = False
        uart.open()
        uart.rts = True
        time.sleep(.2)
        uart.reset_input_buffer()
        uart.rts = False
        start = time.monotonic()

        def receive():
            buf = bytearray()
            last = time.monotonic()
            while time.monotonic() - last < seconds and time.monotonic() - start < 900:
                chunk = uart.read(uart.in_waiting or 1)
                if chunk:
                    last = time.monotonic()
                    log.write(chunk)
                    log.flush()
                    buf.extend(chunk)
                    if len(buf) > 131072 or b"BACKTRACE_END" in buf:
                        break
                elif time.monotonic() - last > .35 and PROMPT.search(clean(buf)):
                    return clean(buf)
            raise TimeoutError("incomplete response; inspect the local capture")

        boot = receive()
        if not all(m in boot for m in ("s31-smp-loader", "OpenSBI", "Enter user space")):
            raise ValueError("unexpected board; no shell commands sent")
        uart.dtr = True
        for command in CASES + ["echo @@END"]:
            log.write(f"\n=== TX {time.monotonic()-start:.2f}s {command} ===\n".encode())
            uart.write((command + "\n").encode())
            uart.flush()
            receive()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path, help="existing log or a new file with --port")
    parser.add_argument("--port", help="reset this USB-UART board and run the cases")
    parser.add_argument("--seconds", type=int, default=45, help="per-command idle timeout")
    parser.add_argument("--linux", type=Path, help="optional historical Linux log")
    args = parser.parse_args()
    if args.port:
        capture(args.port, args.capture, args.seconds)
    result = evaluate(args.capture.read_bytes())
    print(json.dumps({"board": result}))
    if args.linux:
        baseline = evaluate(args.linux.read_bytes())
        common = sorted(set(result["pass"]) & set(baseline["pass"]))
        print(json.dumps({"linux": baseline, "both_pass": common}))
    return 0 if len(result["pass"]) == len(RULES) and result["end"] and not result["fault"] else 1


if __name__ == "__main__":
    sys.exit(main())
