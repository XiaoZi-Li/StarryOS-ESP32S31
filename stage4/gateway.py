"""Local speech relay for a direct cable. No cloud account or stored speech."""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import time
import urllib.request

import numpy as np

RATE = 16000
BLOCK = 800
MAX_OUTPUT = 240 * BLOCK
BOARD = "192.168.1.51"
LOCAL = "192.168.1.50"
QUESTION = "中国的首都是哪里？"


def speak(text):
    action = Path(__file__).with_name("speak.ps1")
    buf = subprocess.run(["pwsh.exe", "-NoProfile", "-NonInteractive", "-File", str(action)],
                         input=base64.b64encode(text.encode()) + b"\n", stdout=subprocess.PIPE,
                         timeout=15, check=True).stdout
    if not 0 < len(buf) or len(buf) % 2 or buf.startswith(b"RIFF"):
        raise RuntimeError("Invalid raw speech")
    x = np.frombuffer(buf, "<i2").astype("f")
    peak = np.max(np.abs(x))
    if peak < 10:
        raise ValueError("Silent speech")
    # Leave headroom and a 100 ms silent interval at both ends.
    # Keep safe headroom while making the board speaker intelligible.
    x = (x * (24000 / peak)).astype("<i2")
    return bytes(3200) + x.tobytes() + bytes(3200)


def recognizer(folder):
    folder = Path(folder)
    if not (folder / "model.int8.onnx").is_file():
        raise FileNotFoundError("Pass --asr with a local SenseVoice int8 folder")
    if (folder/"packages").is_dir():
        sys.path.insert(0, str(folder/"packages"))
    import sherpa_onnx
    decoder = sherpa_onnx.OfflineRecognizer.from_sense_voice(
        model=str(folder/"model.int8.onnx"), tokens=str(folder/"tokens.txt"),
        num_threads=2, language="zh", use_itn=True, provider="cpu")

    def decode(pcm):
        audio = np.frombuffer(pcm, "<i2").astype("f")
        audio -= np.mean(audio)
        scale = float(np.max(np.abs(audio)))
        if scale < 25:
            return ""
        stream = decoder.create_stream()
        stream.accept_waveform(RATE, audio/max(2000, scale*1.1))
        decoder.decode_stream(stream)
        return re.sub(r"<\|[^|]*\|>", "", stream.result.text).strip()
    return decode


def reply(question, opts):
    # Never forward the PCM or contact a remote model endpoint.
    body = {"model": opts.model, "stream": False, "think": False, "keep_alive": "4m",
            "options": {"num_ctx": 1024, "num_predict": 42, "temperature": 0},
            "messages": [{"role": "system", "content": "你是中文语音助手。只用一句最多十六个汉字的中文直接回答，无格式，不复述问题。"},
                         {"role": "user", "content": question}]}
    url = f"http://127.0.0.1:{opts.port}/api/chat"
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with client.open(req, timeout=opts.timeout) as response:
        answer = json.load(response)["message"]["content"].strip()
    if not answer:
        raise ValueError("No model output")
    return answer


def process(decode, raw, opts, demo=False):
    t = time.monotonic()
    q = decode(speak(QUESTION) if demo else raw)
    if not q or (demo and not ("首都" in q and "中国" in q)):
        raise ValueError("No clear question" if not demo else f"Unexpected demo transcript {q!r}")
    if demo:
        print("DEMO ASR", q, flush=True)
    a = reply(q, opts)
    if demo:
        print("DEMO LLM", opts.model, a, flush=True)
        if "北京" not in a:
            raise ValueError("Unexpected demo answer")
    pcm = speak(a)
    if len(pcm) > MAX_OUTPUT:
        raise ValueError("Answer exceeds 6 s, no partial playback")
    pcm += bytes(-len(pcm) % BLOCK)
    print("ASR + LLM + TTS", len(pcm), "bytes", round(time.monotonic()-t, 2), "s", flush=True)
    return pcm


def take(s, size):
    chunks = bytearray()
    while len(chunks) < size:
        data = s.recv(size-len(chunks))
        if not data:
            raise EOFError("Truncated request")
        chunks.extend(data)
    return bytes(chunks)


def serve(decode, opts):
    with socket.socket() as server:
        server.bind((LOCAL, 15931))
        server.listen(1)
        server.settimeout(opts.idle)
        print("READY", LOCAL, 15931, flush=True)
        for i in range(opts.rounds):
            conn, (ip, _) = server.accept()
            with conn:
                if ip != BOARD:
                    raise PermissionError("Only the directly cabled board may use this test")
                conn.settimeout(20)
                kind, count = struct.unpack("<4sI", take(conn, 8))
                if (kind, count) not in [(b"DEMO", 0), (b"MIC1", 64000)]:
                    raise ValueError("Invalid request")
                if kind == b"MIC1" and not opts.mic:
                    raise PermissionError("Use --mic to process live speech locally")
                data = take(conn, count)
                print("REQUEST", i+1, kind.decode(), count, flush=True)
                answer = process(decode, data, opts, kind == b"DEMO")
                conn.sendall(struct.pack("<4sI", b"PCM1", len(answer)) + answer)
                if take(conn, 4) != b"DONE":
                    raise RuntimeError("Board playback failed")
                print("ACK", i+1, "TX drained", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--asr", default=os.environ.get("S31_ASR", "asr"))
    parser.add_argument("--port", type=int, default=11434, help="local Ollama HTTP port")
    parser.add_argument("--model", default="qwen3.5:latest")
    parser.add_argument("--rounds", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=90)
    parser.add_argument("--idle", type=int, default=180)
    parser.add_argument("--mic", action="store_true", help="accept user-initiated ask on the local cable")
    parser.add_argument("--check", action="store_true", help="only run a local synthetic question")
    parser.add_argument("--warmup", action="store_true", help="check the pipeline before binding the socket")
    opts = parser.parse_args()
    decode = recognizer(opts.asr)
    if opts.check or opts.warmup:
        process(decode, b"", opts, True)
    if not opts.check:
        serve(decode, opts)


if __name__ == "__main__":
    main()
