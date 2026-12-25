"""One-shot local launcher for this Windows workstation. No boot or flash actions."""
import argparse
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import time
import urllib.request

BASE = Path(__file__).resolve().parent
SPEECH_PY = Path(os.getenv("S31_PYTHON",r"E:\anaconda3\envs\HuiLun_Robot\python.exe"))
ASR = Path(os.getenv("S31_ASR",r"E:\Work_Record\huilun_gpt\.local\asr"))
MODEL = "qwen3.5:latest"
PORT = 15312


def installed(port):
    try:
        client = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with client.open(f"http://127.0.0.1:{port}/api/tags", timeout=2) as response:
            return MODEL in [m["name"] for m in json.load(response)["models"]]
    except (OSError, ValueError, KeyError):
        return False


def run_board(op):
    subprocess.run([sys.executable, "-B", "-X", "utf8", str(BASE/"board.py"), op],check=True)


def stop_owned(proc):
    if proc and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=8)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def main(op):
    if op not in ("ask", "demo"):
        run_board(op)
        return
    model = gateway = None
    try:
        port = PORT
        if installed(11434):
            port = 11434
        elif not installed(port):
            with socket.socket() as check:
                check.bind(("127.0.0.1", port))
            exe = Path(os.environ["LOCALAPPDATA"])/"Programs"/"Ollama"/"ollama.exe"
            env = dict(os.environ, OLLAMA_HOST=f"127.0.0.1:{port}", OLLAMA_NO_CLOUD="1",
                       OLLAMA_NUM_PARALLEL="1", OLLAMA_CONTEXT_LENGTH="1024")
            print("启动本机 Ollama，首次加载可能需要几分钟。", flush=True)
            model = subprocess.Popen([str(exe), "serve"], env=env,
                                     creationflags=subprocess.CREATE_NO_WINDOW,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            deadline=time.monotonic()+130
            while not installed(port):
                if model.poll() is not None or time.monotonic()>deadline:
                    raise RuntimeError("请检查本机 Ollama 和已下载的 qwen3.5:latest")
                time.sleep(1)
        print("预热中文语音识别、本机 Qwen 和中文合成。", flush=True)
        cmd=[str(SPEECH_PY),"-B","-X","utf8","-u",str(BASE/"gateway.py"),
             "--asr",str(ASR),"--port",str(port),"--timeout","180","--warmup"]
        if op=="ask":
            cmd.append("--mic")
        gateway = subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True, encoding="utf8")
        for line in gateway.stdout:
            print(line.rstrip(),flush=True)
            if line.startswith("READY "):
                break
        else:
            raise RuntimeError("服务未就绪，请检查本机模型和 192.168.1.50 网线直连")
        run_board(op)
        if gateway.wait(timeout=12)!=0:
            raise RuntimeError("没有收到板端完成信号")
        print(gateway.stdout.read().strip())
    finally:
        stop_owned(gateway)
        stop_owned(model)


if __name__=="__main__":
    ap=argparse.ArgumentParser()
    ap.add_argument("action",nargs="?",choices=["probe","tone","echo","demo","ask","test"])
    op=ap.parse_args().action
    if not op:
        print("1 低音量提示音    2 录音两秒并回放    3 合成问题演示")
        print("4 真实语音问答    5 芯片检测          6 完整录放音测试")
        op=dict(zip("123456","tone echo demo ask probe test".split())).get(input("选择编号，直接回车退出 > ").strip())
    if op:
        try:
            main(op)
            print("板端命令已完成。实际音量和清晰度请以接入喇叭后的听感为准。")
        except (OSError,RuntimeError,subprocess.SubprocessError) as exc:
            print("未完成",exc,file=sys.stderr)
            sys.exit(1)
