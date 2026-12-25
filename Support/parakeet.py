"""Warm Parakeet (v2 or v3) for Dive. Reads audio on stdin, writes one JSON line per request.
Request: uint32 id, uint32 sample count, then float32 samples at 16 kHz mono.
Runs offline, saves nothing, and exits when Dive closes the pipe."""
import json, os, struct, sys
os.environ["HF_HUB_OFFLINE"] = "1"
out, sys.stdout = sys.stdout, sys.stderr   # library prints must not reach Dive
import mlx.core as mx
import mlx.nn as nn
import numpy as np
from parakeet_mlx import from_pretrained
from parakeet_mlx.audio import get_logmel

mx.set_cache_limit(64 * 1024 * 1024)
model = from_pretrained(sys.argv[1])
# 8-bit weights: the same words on the test clips, twice as fast, about 0.65 GB less memory.
nn.quantize(model, group_size=64, bits=8, class_predicate=lambda _, m: isinstance(m, nn.Linear) and m.weight.shape[-1] % 64 == 0)
mx.eval(model.parameters())
mx.clear_cache()

def hear(samples):
    return model.generate(get_logmel(mx.array(samples), model.preprocessor_config))[0].text.strip()

def send(**row):
    out.write(json.dumps(row) + "\n"); out.flush()

for seconds in (1, 2, 3, 5):
    hear(np.zeros(seconds * 16000, np.float32))
send(ready=True)
MAX_SAMPLES = 16000 * 30  # 30 s @ 16 kHz mono; guards against corrupt/malicious frame headers.
pipe = sys.stdin.buffer
while len(head := pipe.read(8)) == 8:
    number, count = struct.unpack("<II", head)
    if count > MAX_SAMPLES:
        send(id=number, error=True, error_type="FrameTooLarge")
        break
    data = pipe.read(count * 4)
    if len(data) < count * 4: break
    try: send(id=number, text=hear(np.frombuffer(data, "<f4")))
    except Exception as exc: send(id=number, error=True, error_type=type(exc).__name__)
