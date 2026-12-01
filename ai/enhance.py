"""Run the FSRCNN x2 luma model on planar, limited-range 10-bit video."""
import os
import sys

import numpy as np
import onnxruntime as ort


def main():
    model_file, width, height = sys.argv[1:]
    width, height = int(width), int(height)
    pixels = width * height
    options = ort.SessionOptions()
    options.intra_op_num_threads = min(4, os.cpu_count() or 1)
    options.inter_op_num_threads = 1
    model = ort.InferenceSession(model_file, sess_options=options, providers=["CPUExecutionProvider"])
    previous = enhanced = None
    while frame := sys.stdin.buffer.read(3 * pixels):
        if len(frame) != 3 * pixels:
            raise ValueError("Incomplete video frame")
        if frame != previous:
            samples = np.frombuffer(frame, dtype="<u2")
            luma = samples[:pixels].astype(np.float32).reshape(1, 1, height, width)
            luma = (luma - 64) / 876
            output = model.run(None, {"luma": luma})[0]
            luma = np.rint(output * 876 + 64).clip(64, 940).astype("<u2")
            chroma = samples[pixels:].reshape(2, height // 2, width // 2)
            chroma = chroma.repeat(2, axis=1).repeat(2, axis=2)
            enhanced = luma.tobytes() + chroma.tobytes()
            previous = frame
        sys.stdout.buffer.write(enhanced)


if __name__ == "__main__":
    main()
