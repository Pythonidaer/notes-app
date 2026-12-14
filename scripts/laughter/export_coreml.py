#!/usr/bin/env python3
"""Convert the Gillick ResNet to Core ML and write the feature constants the app uses.

The virtualenv stays on the host. Notes Dev loads the written model and mel basis.
"""

import json
import sys
from pathlib import Path

import librosa
import numpy as np
import torch
from scipy.signal import butter, filtfilt, lfilter_zi
from scipy.signal.windows import hann

REPO = Path(__file__).resolve().parents[2]
MODEL_ROOT = REPO / "tools" / "laughter-detection"
OUT = REPO / "macos" / "Notes" / "Models"
FIXTURES = REPO / "macos" / "NotesTests" / "Fixtures" / "LaughGoldens"
CHECKPOINT = MODEL_ROOT / "checkpoints/in_use/resnet_with_augmentation/best.pth.tar"
sys.path.insert(0, str(MODEL_ROOT / "utils"))
sys.path.insert(0, str(MODEL_ROOT))

import audio_utils  # noqa: E402
import models  # noqa: E402
import torch_utils  # noqa: E402


def main():
    import coremltools as ct

    network = models.ResNetBigger(
        dropout_rate=0.0, linear_layer_size=128, filter_sizes=[128, 64, 32, 32])
    torch_utils.load_checkpoint(str(CHECKPOINT), network)
    network.eval()
    example = torch.zeros(2, 1, 44, 128)
    with torch.no_grad():
        probed = network(example)
    if tuple(probed.shape) != (2, 1):
        sys.exit(f"Unexpected model output shape {tuple(probed.shape)}")

    traced = torch.jit.trace(network, example)
    mlmodel = ct.convert(
        traced,
        convert_to="mlprogram",
        inputs=[ct.TensorType(
            name="melWindow",
            shape=(ct.RangeDim(1, 32, default=1), 1, 44, 128),
            dtype=np.float32,
        )],
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT32,
    )
    OUT.mkdir(parents=True, exist_ok=True)
    package = OUT / "LaughterResNet.mlpackage"
    mlmodel.save(str(package))

    rng = np.random.default_rng(0)
    sample = rng.standard_normal((4, 1, 44, 128)).astype(np.float32)
    with torch.no_grad():
        torch_out = network(torch.from_numpy(sample)).numpy().reshape(-1)
    coreml_out = mlmodel.predict({"melWindow": sample})
    coreml_values = np.array(next(iter(coreml_out.values()))).reshape(-1)
    delta = float(np.max(np.abs(torch_out - coreml_values)))
    print(f"Core ML versus PyTorch max abs diff {delta:.8f}")
    if delta > 1e-4:
        sys.exit("Core ML probabilities do not match PyTorch.")

    basis = librosa.filters.mel(sr=8000, n_fft=2048, n_mels=128).astype(np.float32)
    basis.tofile(OUT / "MelBasis.bin")

    b, a = butter(2, 0.01)
    zi = lfilter_zi(b, a)
    signal = np.linspace(0.1, 0.9, 32)
    smoothed = filtfilt(b, a, signal)
    (OUT / "LaughLowpass.json").write_text(json.dumps({
        "b": [float(value) for value in b],
        "a": [float(value) for value in a],
        "zi": [float(value) for value in zi],
    }))

    seconds = np.arange(16_000) / 16_000
    waveform = np.sin(2 * np.pi * 440 * seconds).astype(np.float32)
    resampled = librosa.resample(waveform, orig_sr=16_000, target_sr=8_000).astype(np.float32)
    features = audio_utils.featurize_melspec(y=resampled, sr=8000, hop_length=186).astype(np.float32)
    padded = np.pad(resampled, (1024, 1024))
    frame = padded[:2048] * hann(2048, sym=False).astype(np.float32)
    power = np.abs(np.fft.rfft(frame)) ** 2

    FIXTURES.mkdir(parents=True, exist_ok=True)
    resampled.tofile(FIXTURES / "resampled.f32")
    features.tofile(FIXTURES / "mel.f32")
    frame.astype(np.float32).tofile(FIXTURES / "frame.f32")
    power.astype(np.float32).tofile(FIXTURES / "power.f32")
    (FIXTURES / "lowpass.json").write_text(json.dumps({
        "input": [float(value) for value in signal],
        "output": [float(value) for value in smoothed],
    }))
    print(f"Wrote {package}")
    print(f"Mel basis {basis.shape} features {features.shape} resampled {resampled.shape}")


if __name__ == "__main__":
    main()
