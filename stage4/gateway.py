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


def speak(text, peak_target):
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
    x = (x * (peak_target / peak)).astype("<i2")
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
    # Only text is sent to an explicitly configured OpenAI-compatible endpoint.
    body = {"model": opts.model, "stream": False, "think": False, "keep_alive": "4m",
            "options": {"num_ctx": 1024, "num_predict": 42, "temperature": 0},
            "messages": [{"role": "system", "content": "你是中文语音助手。只用一句最多十六个汉字的中文直接回答，无格式，不复述问题。"},
                         {"role": "user", "content": question}]}
    if opts.provider == "openai-compatible":
        url = opts.base_url.rstrip("/") + "/chat/completions"
        headers = {"Content-Type": "application/json"}
        if opts.api_key:
            headers["Authorization"] = f"Bearer {opts.api_key}"
        body = {
            "model": opts.model,
            "stream": False,
            "temperature": 0,
            "max_tokens": 42,
            "messages": body["messages"],
        }
    else:
        url = f"http://127.0.0.1:{opts.port}/api/chat"
        headers = {"Content-Type": "application/json"}
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(url, json.dumps(body).encode(), headers)
    with client.open(req, timeout=opts.timeout) as response:
        payload = json.load(response)
        if opts.provider == "openai-compatible":
            answer = payload["choices"][0]["message"]["content"].strip()
        else:
            answer = payload["message"]["content"].strip()
    if not answer:
        raise ValueError("No model output")
    return answer


def process(decode, raw, opts, demo=False):
    t = time.monotonic()
    pcm = speak(QUESTION, opts.tts_peak) if demo else raw
    if opts.vad and not demo:
        samples = np.frombuffer(pcm, "<i2").astype("f")
        frame = 400
        active = []
        for offset in range(0, len(samples), frame):
            chunk = samples[offset:offset + frame]
            if len(chunk) and float(np.sqrt(np.mean(chunk * chunk))) >= opts.vad_rms_threshold:
                active.append(offset // frame)
        if active:
            first = max(0, active[0] - 2) * frame
            last = min(len(samples), (active[-1] + 3) * frame)
            pcm = samples[first:last].astype("<i2").tobytes()
            print("VAD frames", len(active), "trimmed", len(pcm), "bytes", flush=True)
        else:
            print("VAD no voice activity", flush=True)
    q = decode(pcm)
    if not q or (demo and not ("首都" in q and "中国" in q)):
        raise ValueError("No clear question" if not demo else f"Unexpected demo transcript {q!r}")
    if demo:
        print("DEMO ASR", q, flush=True)
    a = reply(q, opts)
    if demo:
        print("DEMO LLM", opts.model, a, flush=True)
        if "北京" not in a:
            raise ValueError("Unexpected demo answer")
    pcm = speak(a, opts.tts_peak)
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
            try:
                conn, (ip, _) = server.accept()
            except socket.timeout:
                continue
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
    parser.add_argument("--provider", default=os.environ.get("S31_LLM_PROVIDER", "ollama"))
    parser.add_argument("--base-url", default=os.environ.get("S31_LLM_BASE_URL", ""))
    parser.add_argument("--api-key", default=os.environ.get("S31_LLM_API_KEY", ""))
    parser.add_argument("--tts-peak", type=int, default=int(os.environ.get("S31_TTS_PEAK", "24000")))
    parser.add_argument("--vad-rms-threshold", type=float, default=float(os.environ.get("S31_VAD_RMS_THRESHOLD", "18")))
    parser.add_argument("--vad", action=argparse.BooleanOptionalAction, default=os.environ.get("S31_VAD", "1") != "0")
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
