"""Local-only configuration for the S31 voice gateway."""
from pathlib import Path
import json
import os

DEFAULTS = {
    "board_port": "COM6",
    "board_ip": "192.168.1.51",
    "pc_ip": "192.168.1.50",
    "speech_python": r"E:\anaconda3\envs\HuiLun_Robot\python.exe",
    "asr_path": r"E:\Work_Record\huilun_gpt\.local\asr",
    "llm_provider": "ollama",
    "llm_base_url": "http://127.0.0.1:11434",
    "llm_model": "qwen3.5:latest",
    "llm_api_key": "",
    "tts_peak": 24000,
    "vad_enabled": True,
    "vad_rms_threshold": 18,
}

CONFIG_PATH = Path(
    os.getenv("S31_CONFIG", Path(os.getenv("LOCALAPPDATA", Path.home())) / "S31Voice" / "config.json")
)
PUBLIC_FIELDS = tuple(key for key in DEFAULTS if key != "llm_api_key")


def load():
    values = dict(DEFAULTS)
    try:
        values.update(json.loads(CONFIG_PATH.read_text(encoding="utf-8")))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        pass
    return values


def public(values):
    result = {key: values.get(key, DEFAULTS[key]) for key in PUBLIC_FIELDS}
    result["llm_api_key_set"] = bool(values.get("llm_api_key"))
    return result


def save(patch):
    values = load()
    for key in DEFAULTS:
        if key in patch and key != "llm_api_key":
            values[key] = patch[key]
    if patch.get("llm_api_key"):
        values["llm_api_key"] = str(patch["llm_api_key"])
    CONFIG_PATH.parent.mkdir(parents=True, exist_ok=True)
    temporary = CONFIG_PATH.with_suffix(".tmp")
    temporary.write_text(json.dumps(values, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    temporary.replace(CONFIG_PATH)
    return values
