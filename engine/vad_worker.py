"""16 kHz float32 mono in, one probability byte per 512 samples out."""
from importlib.metadata import distribution
import sys
import numpy as np
import onnxruntime as ort


def run():
    model = distribution("silero-vad").locate_file("silero_vad/data/silero_vad.onnx")
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    session = ort.InferenceSession(str(model), options, providers=["CPUExecutionProvider"])
    state = np.zeros((2, 1, 128), dtype=np.float32)
    audio = np.zeros((1, 576), dtype=np.float32)
    rate = np.array(16000, dtype=np.int64)
    while len(data := sys.stdin.buffer.read(2048)) == 2048:
        audio[0, 64:] = np.frombuffer(data, dtype="<f4")
        prob, state = session.run(None, {"input": audio, "state": state, "sr": rate})
        audio[0, :64] = audio[0, -64:]
        sys.stdout.buffer.write(bytes([round(float(prob.item()) * 255)]))
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    run()
