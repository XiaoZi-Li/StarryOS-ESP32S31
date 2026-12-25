"""Run a bounded sequence on the current boot and preserve only test metrics."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

from summarize import check


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("output", type=Path)
    ap.add_argument("--rounds", type=int, default=5)
    args = ap.parse_args()
    if not __debug__ or not 1 <= args.rounds <= 100:
        ap.error("Use 1..100 rounds and do not use -O")
    with args.output.open("x", encoding="utf8") as dest:
        for n in range(1, args.rounds + 1):
            proc = subprocess.run([sys.executable,"-B","-X","utf8",str(Path(__file__).with_name("board.py")),"test"],
                                  capture_output=True, timeout=100, text=True, encoding="utf8")
            data = proc.stdout.replace("AUDIO_EXIT=", "END=").splitlines()
            item = {"round":n,"op":"test","ok":proc.returncode==0,"data":data}
            dest.write(json.dumps(item) + "\n")
            dest.flush()
            if not item["ok"]:
                sys.exit(proc.stderr or str(item))
            time.sleep(1)
    print(json.dumps(check(args.output, args.rounds), indent=2))


if __name__ == "__main__":
    main()
