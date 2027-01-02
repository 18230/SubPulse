"""Offline stress run with bundled sample only. Does not touch the system clipboard."""
import argparse
import array
import base64
import contextlib
import ctypes
import json
import os
from pathlib import Path
import subprocess
import time
import wave

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "engine"
PYTHON = RUNTIME / ".venv/bin/python"


class RUsageV2(ctypes.Structure):
    """Darwin sys/resource.h rusage_info_v2, including its trailing fields."""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [
        (name, ctypes.c_uint64) for name in (
            "user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size "
            "resident_size phys_footprint proc_start_abstime proc_exit_abstime "
            "child_user_time child_system_time child_pkg_idle_wkups child_interrupt_wkups "
            "child_pageins child_elapsed_abstime diskio_bytesread diskio_byteswritten"
        ).split()
    ]


def memory(pid):
    usage = RUsageV2()
    if ctypes.CDLL(None).proc_pid_rusage(pid, 2, ctypes.byref(usage)):
        raise RuntimeError(f"Unable to sample worker {pid}")
    return dict(rss_kib=usage.resident_size // 1024, footprint_kib=usage.phys_footprint // 1024)


@contextlib.contextmanager
def models():
    proc = subprocess.Popen([PYTHON, "-I", "-B", "-u", RUNTIME / "asr_worker.py"],
                            env=dict(os.environ, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1"),
                            text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    def call(expected, **req):
        print(json.dumps(req), file=proc.stdin, flush=True)
        for line in proc.stdout:
            evt = json.loads(line)
            if evt["event"] == expected:
                return evt
            if evt["event"] == "error":
                raise RuntimeError(evt)
        raise RuntimeError("worker stopped")
    try:
        call("loaded", cmd="load", model="mlx-community/Qwen3-ASR-1.7B-8bit")
        call("loaded", cmd="load_mt", model="mlx-community/Hy-MT2-1.8B-4bit")
        yield proc, call
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        if proc.returncode:
            raise RuntimeError(f"worker exit {proc.returncode}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["cycles", "voice", "captions", "idle"])
    parser.add_argument("count", type=int, help="seconds for idle and captions, iterations otherwise")
    args = parser.parse_args()
    with wave.open(str(ROOT / "android/app/src/main/res/raw/example.wav")) as f:
        assert (f.getframerate(), f.getsampwidth(), f.getnchannels()) == (16000, 2, 1)
        samples = array.array("h", f.readframes(f.getnframes()))
    audio = base64.b64encode(array.array("f", (v/32768 for v in samples))).decode()
    start = time.monotonic()
    def report(n, pid, **more):
        print(json.dumps(dict(mode=args.mode, n=n, seconds=round(time.monotonic()-start,2),
                              pid=pid, **memory(pid), **more)), flush=True)
    if args.mode == "cycles":
        for i in range(args.count):
            with models() as (proc, call):
                report(i+1, proc.pid)
    else:
        with models() as (proc, call):
            start = time.monotonic()
            report(0, proc.pid)
            i = 0
            while (i < args.count if args.mode == "voice" else time.monotonic()-start < args.count):
                i += 1
                if args.mode == "idle":
                    time.sleep(min(60, max(0, args.count-(time.monotonic()-start))))
                    report(i, proc.pid)
                    continue
                then = time.monotonic()
                out = call("result", cmd="transcribe", seq=i, utterance_id=i, is_final=True,
                           pcm_b64=audio, do_translate=args.mode == "captions")
                if out["seq"] != i or "weather" not in out["text"].lower():
                    raise RuntimeError(out)
                if args.mode == "captions" and not out.get("translated"):
                    raise RuntimeError(out)
                cost = time.monotonic()-then
                report(i, proc.pid, ms=round(cost*1000))
                if args.mode == "captions":
                    time.sleep(max(0, min(len(samples)/16000-cost, args.count-(time.monotonic()-start))))
    print("PASS", args.mode, args.count, flush=True)


if __name__ == "__main__":
    main()
