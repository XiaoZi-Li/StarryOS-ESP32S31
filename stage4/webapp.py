"""Warm local web trigger for the S31 board microphone and speaker."""
import atexit
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import os
import re
import subprocess
import sys
import threading
import time
import urllib.request

import serial
import config

BASE = Path(__file__).resolve().parent
PAGE = BASE / "web" / "index.html"
HOST = "127.0.0.1"
PORT = 15932
OLLAMA_EXE = Path(os.getenv("LOCALAPPDATA", "")) / "Programs" / "Ollama" / "ollama.exe"
OLLAMA_PORT = 15312
ASK_TIMEOUT = 130


def model_installed(port, model):
    try:
        client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with client.open(f"http://127.0.0.1:{port}/api/tags", timeout=2) as response:
            return model in [item["name"] for item in json.load(response)["models"]]
    except (OSError, ValueError, KeyError):
        return False


class Runtime:
    def __init__(self):
        self.lock = threading.Lock()
        self.serial = None
        self.gateway = None
        self.ollama = None
        self.model_port = None
        self.ready = False
        self.cfg = config.load()

    def start(self):
        provider = self.cfg.get("llm_provider", "ollama")
        model = self.cfg.get("llm_model", "qwen3.5:latest")
        self.model_port = 11434
        if provider == "ollama" and not model_installed(self.model_port, model):
            if not OLLAMA_EXE.is_file():
                raise FileNotFoundError(OLLAMA_EXE)
            env = dict(
                os.environ,
                OLLAMA_HOST=f"127.0.0.1:{OLLAMA_PORT}",
                OLLAMA_NO_CLOUD="1",
                OLLAMA_NUM_PARALLEL="1",
                OLLAMA_CONTEXT_LENGTH="1024",
            )
            self.ollama = subprocess.Popen(
                [str(OLLAMA_EXE), "serve"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            )
            self.model_port = OLLAMA_PORT
            deadline = time.monotonic() + 130
            while not model_installed(self.model_port, model):
                if self.ollama.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("本机 Ollama 未就绪")
                time.sleep(1)

        command = [
            str(self.cfg.get("speech_python", r"E:\anaconda3\envs\HuiLun_Robot\python.exe")),
            "-B", "-X", "utf8", "-u", str(BASE / "gateway.py"),
            "--asr", str(self.cfg.get("asr_path", r"E:\Work_Record\huilun_gpt\.local\asr")),
            "--port", str(self.model_port), "--timeout", "180", "--warmup", "--mic",
            "--rounds", "10000", "--provider", provider, "--model", model,
            "--base-url", str(self.cfg.get("llm_base_url", "")),
            "--tts-peak", str(self.cfg.get("tts_peak", 24000)),
            "--vad-rms-threshold", str(self.cfg.get("vad_rms_threshold", 18)),
            "--vad" if self.cfg.get("vad_enabled", True) else "--no-vad",
        ]
        gateway_env = dict(
            os.environ,
            S31_LLM_API_KEY=str(self.cfg.get("llm_api_key", "")),
        )
        self.gateway = subprocess.Popen(
            command, cwd=BASE.parent, env=gateway_env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, encoding="utf-8", errors="replace",
        )
        deadline = time.monotonic() + 240
        while time.monotonic() < deadline:
            line = self.gateway.stdout.readline()
            if line:
                print("GATEWAY", line.rstrip(), flush=True)
                if line.startswith("READY "):
                    break
            elif self.gateway.poll() is not None:
                raise RuntimeError("本地语音网关提前退出")
        else:
            raise TimeoutError("本地语音网关预热超时")
        threading.Thread(target=self._drain_gateway, daemon=True).start()
        self.connect_board()
        self.ready = True

    def _drain_gateway(self):
        if self.gateway is None or self.gateway.stdout is None:
            return
        for line in self.gateway.stdout:
            print("GATEWAY", line.rstrip(), flush=True)

    def connect_board(self):
        port = serial.Serial(port=None, baudrate=115200, timeout=0.15)
        port.dtr = port.rts = False
        port.port = str(self.cfg.get("board_port", "COM6"))
        port.open()
        port.dtr = True
        time.sleep(0.25)
        port.reset_input_buffer()
        port.write(b"echo S31_''READY\n")
        data = bytearray()
        deadline = time.monotonic() + 25
        while time.monotonic() < deadline and b"S31_READY" not in data:
            data.extend(port.read(port.in_waiting or 1))
        if b"S31_READY" not in data:
            port.close()
            raise TimeoutError("板端 shell 未在 25 秒内就绪")
        self.serial = port
        print("BOARD ready", port.port, flush=True)

    def ask(self):
        with self.lock:
            if self.gateway is None or self.gateway.poll() is not None:
                raise RuntimeError("本地语音网关已退出，请重启 Web.cmd")
            if self.serial is None or not self.serial.is_open:
                self.connect_board()
            self.serial.write(b"s31voice ask; echo AUDIO_EXIT=$?\n")
            data = bytearray()
            deadline = time.monotonic() + ASK_TIMEOUT
            while time.monotonic() < deadline:
                data.extend(self.serial.read(self.serial.in_waiting or 1))
                if re.search(rb"\nAUDIO_EXIT=\d+\r*\n", data):
                    break
            plain = re.sub(rb"\x1b\[[0-9;]*[mK]|\x00|\r", b"", data).decode(
                "utf-8", "replace"
            )
            if "VOICE ask PASS rc=0" not in plain or "AUDIO_EXIT=0" not in plain:
                raise RuntimeError(plain[-3000:] or "板端问答没有完成")
            return plain

    def shutdown(self):
        if self.serial is not None:
            self.serial.close()
            self.serial = None
        for process in (self.gateway, self.ollama):
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()


RUNTIME = Runtime()
atexit.register(RUNTIME.shutdown)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        print("WEB", format % args, flush=True)

    def send_bytes(self, status, content_type, body):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path in ("/", "/index.html"):
            self.send_bytes(200, "text/html; charset=utf-8", PAGE.read_bytes())
        elif self.path == "/health":
            body = json.dumps(
                {"ok": RUNTIME.ready, "board": RUNTIME.serial is not None,
                 "config": config.public(RUNTIME.cfg)},
                ensure_ascii=False,
            ).encode("utf-8")
            self.send_bytes(200 if RUNTIME.ready else 503, "application/json", body)
        elif self.path == "/api/config":
            self.send_bytes(200, "application/json", json.dumps(
                config.public(RUNTIME.cfg), ensure_ascii=False
            ).encode("utf-8"))
        else:
            self.send_bytes(404, "text/plain; charset=utf-8", b"not found")

    def do_POST(self):
        if self.path == "/api/config":
            try:
                length = int(self.headers.get("Content-Length", "0"))
                patch = json.loads(self.rfile.read(length) or b"{}")
                RUNTIME.cfg = config.save(patch)
                body = json.dumps({"ok": True, "restart_required": True,
                                   "config": config.public(RUNTIME.cfg)},
                                  ensure_ascii=False).encode("utf-8")
                self.send_bytes(200, "application/json", body)
            except Exception as error:
                self.send_bytes(400, "application/json", json.dumps(
                    {"ok": False, "error": str(error)}, ensure_ascii=False
                ).encode("utf-8"))
            return
        if self.path != "/api/ask":
            self.send_bytes(404, "text/plain; charset=utf-8", b"not found")
            return
        try:
            output = RUNTIME.ask()
            body = json.dumps({"ok": True, "output": output}, ensure_ascii=False).encode("utf-8")
            self.send_bytes(200, "application/json", body)
        except Exception as error:
            print("ASK_ERROR", repr(error), flush=True)
            body = json.dumps({"ok": False, "error": str(error)}, ensure_ascii=False).encode("utf-8")
            self.send_bytes(502, "application/json", body)


def main():
    if not PAGE.is_file():
        raise FileNotFoundError(PAGE)
    RUNTIME.start()
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"S31 web ready http://{HOST}:{PORT}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        RUNTIME.shutdown()


if __name__ == "__main__":
    main()
