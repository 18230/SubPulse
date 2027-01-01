"""JSONL engine fixture. Intentionally sends duplicate, stale and late corrections."""
import json
import sys
import time


def emit(event, **data):
    print(json.dumps(dict(event=event, **data)), flush=True)


emit("ready")
for line in sys.stdin:
    request = json.loads(line)
    command = request["cmd"]
    if command == "load_mt":
        model = request["model"]
        emit("loaded", kind="mt", model=model)
    elif command == "prepare_dictation":
        emit("dictation_ready", model=model, ready=True)
    elif command == "correct_dictation":
        assert request["model"] == model
        if request["text"] == "慢":
            time.sleep(3.15)
        emit("corrected", id="old", text="错")
        emit("corrected", id=request["id"], text="流式识别")
        emit("corrected", id=request["id"], text="重复")
    elif command == "translate":
        emit("translated", seq=request["seq"], translated="translation")
    elif command == "quit":
        break
