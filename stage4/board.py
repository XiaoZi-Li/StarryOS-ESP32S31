"""Send one fixed operation via the pinned S31 USB UART, without resetting."""
import re
import sys
import time

import serial

sys.path.insert(0, r"E:\ESP\S31")
from device import names

OPS = {"probe", "tone", "echo", "ask", "demo", "test"}


def run(op):
    if op not in OPS:
        raise ValueError("Unknown operation")
    ports = names()
    if len(ports) != 1:
        raise OSError("请接好原板的 USB 转串口，并关闭串口监视器")
    with serial.Serial(port=None, baudrate=115200, timeout=.15) as port:
        port.port = ports[0]
        port.dtr = port.rts = False
        port.open()
        port.dtr = True
        time.sleep(.25)
        port.reset_input_buffer()
        # Split the marker so the command echo does not count as a reply.
        port.write(b"echo S31_''READY\n")
        if b"S31_READY" not in port.read_until(b"S31_READY", 8192):
            # 132 starts the network and shell after the serial boot banner.
            # Keep the command path usable after a board reset without
            # changing the firmware or forcing another reset here.
            end = time.monotonic()+25
            buf = b""
            while b"S31_READY" not in buf:
                if time.monotonic()>end:
                    raise TimeoutError("串口没有收到 shell 回应，请确认已进入 132 版或音频测试 Linux")
                buf += port.read(port.in_waiting or 1)
        time.sleep(.2)
        if op in ("ask", "echo"):
            print("靠近板上麦克风，倒计时后说一句短话，例如“中国的首都在哪？”", flush=True)
            for second in (3,2,1):
                print(second, end=" ", flush=True)
                time.sleep(1)
        port.write(f"s31voice {op}; echo AUDIO_EXIT=$?\n".encode("ascii"))
        if op in ("ask", "echo"):
            time.sleep(.45)
            print("\n现在说话，录音两秒。", flush=True)
        data = bytearray()
        end = time.monotonic()+85
        while time.monotonic()<end:
            data.extend(port.read(port.in_waiting or 1))
            if re.search(rb"\nAUDIO_EXIT=\d+\r*\n", data) or b"BACKTRACE_END" in data:
                break
        plain = re.sub(rb"\x1b\[[0-9;]*[mK]|\x00|\r", b"", data).decode("utf8","replace")
        for line in plain.splitlines():
            if line.startswith(("S31 mode=", "WIRE ", "MIC ", "REPLY ", "VOICE ", "open pcm:", "AUDIO_EXIT=")):
                print(line, flush=True)
        return f"VOICE {op} PASS rc=0" in plain and "\nAUDIO_EXIT=0\n" in plain


if __name__=="__main__":
    sys.exit(0 if run(sys.argv[1]) else 1)
