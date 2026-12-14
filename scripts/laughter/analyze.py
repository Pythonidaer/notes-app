#!/usr/bin/env python3
"""Run Gillick laughter detection on the 16 kHz WAV copies.

Uses the same threshold, minimum length, lowpass, and segment function as
segment_laughter.py. Does not write cut laugh clips. The model resamples its
features to 8 kHz itself.
"""

import argparse
import csv
import json
import sys
from functools import partial
from pathlib import Path

import librosa
import numpy as np
import torch
from tqdm import tqdm

REPO = Path(__file__).resolve().parents[2]
MODEL_ROOT = REPO / "tools" / "laughter-detection"
WAV_DIR = REPO / "laughter-test" / "wav"
SEGMENTS_DIR = REPO / "laughter-test" / "segments"
RESULTS = REPO / "laughter-test" / "results.csv"
sys.path.insert(0, str(MODEL_ROOT / "utils"))
sys.path.insert(0, str(MODEL_ROOT))

import audio_utils
import configs
import data_loaders
import laugh_segmenter
import torch_utils


def union_seconds(segments):
    """Duration covered by the segments, counting an overlap once."""
    if not segments:
        return 0.0
    ordered = sorted((start, end) for start, end in segments)
    total = 0.0
    start, end = ordered[0]
    for next_start, next_end in ordered[1:]:
        if next_start <= end:
            end = max(end, next_end)
        else:
            total += end - start
            start, end = next_start, next_end
    return total + (end - start)


def detect(model, feature_fn, audio_path, device, threshold, min_length, expand_channel_dim):
    dataset = data_loaders.SwitchBoardLaughterInferenceDataset(
        audio_path=str(audio_path), feature_fn=feature_fn, sr=8000)
    if len(dataset) <= 0:
        raise RuntimeError(f"{audio_path.name} is too short for a 44-frame window.")
    collate = partial(audio_utils.pad_sequences_with_labels, expand_channel_dim=expand_channel_dim)
    loader = torch.utils.data.DataLoader(
        dataset, num_workers=0, batch_size=8, shuffle=False, collate_fn=collate)
    probabilities = []
    for model_inputs, _ in tqdm(loader, desc=audio_path.name):
        batch = torch.from_numpy(model_inputs).float().to(device)
        predictions = model(batch).cpu().detach().numpy().squeeze()
        if len(predictions.shape) == 0:
            probabilities.append(float(predictions))
        else:
            probabilities.extend(float(value) for value in predictions)
    probabilities = np.array(probabilities)
    file_length = audio_utils.get_audio_length(str(audio_path))
    frames_per_second = len(probabilities) / float(file_length)
    smoothed = laugh_segmenter.lowpass(probabilities)
    return laugh_segmenter.get_laughter_instances(
        smoothed, threshold=threshold, min_length=min_length, fps=frames_per_second)


def metrics(audio_path, segments):
    duration = float(librosa.get_duration(path=str(audio_path)))
    minutes = duration / 60.0
    laughter = union_seconds(segments)
    return {
        "file": audio_path.name,
        "duration_seconds": round(duration, 3),
        "duration_minutes": round(minutes, 6),
        "laugh_count": len(segments),
        "laughs_per_minute": round(len(segments) / minutes, 3),
        "laughter_seconds": round(laughter, 3),
        "laughter_seconds_per_minute": round(laughter / minutes, 3),
        "segments": [
            {"start": round(start, 3), "end": round(end, 3), "duration": round(end - start, 3)}
            for start, end in segments
        ],
    }


def load_model(device):
    config = configs.CONFIG_MAP["resnet_with_augmentation"]
    model = config["model"](
        dropout_rate=0.0,
        linear_layer_size=config["linear_layer_size"],
        filter_sizes=config["filter_sizes"],
    )
    model.set_device(device)
    checkpoint = MODEL_ROOT / "checkpoints/in_use/resnet_with_augmentation/best.pth.tar"
    if not checkpoint.is_file():
        raise RuntimeError(f"Model checkpoint not found at {checkpoint}")
    torch_utils.load_checkpoint(str(checkpoint), model)
    model.eval()
    return model, config["feature_fn"], config["expand_channel_dim"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--threshold", type=float, default=0.5)
    parser.add_argument("--min_length", type=float, default=0.2)
    args = parser.parse_args()
    wavs = sorted(WAV_DIR.glob("*.wav"), key=lambda path: librosa.get_duration(path=str(path)), reverse=True)
    if not wavs:
        sys.exit(f"No WAV files in {WAV_DIR}")
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    print(f"Using device {device}")
    model, feature_fn, expand_channel_dim = load_model(device)
    SEGMENTS_DIR.mkdir(parents=True, exist_ok=True)
    rows = []
    for audio_path in wavs:
        segments = detect(
            model, feature_fn, audio_path, device, args.threshold, args.min_length, expand_channel_dim)
        row = metrics(audio_path, segments)
        row["threshold"] = args.threshold
        row["min_length"] = args.min_length
        destination = SEGMENTS_DIR / f"{audio_path.stem}.json"
        destination.write_text(json.dumps(row, indent=2) + "\n")
        rows.append(row)
        print(
            f"{row['file']}: {row['laugh_count']} laughs, "
            f"{row['laughs_per_minute']} per minute, "
            f"{row['laughter_seconds_per_minute']} laughter seconds per minute"
        )
    fieldnames = [
        "file", "duration_seconds", "laugh_count", "laughs_per_minute",
        "laughter_seconds", "laughter_seconds_per_minute", "threshold", "min_length",
    ]
    with RESULTS.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=fieldnames, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)
    print(f"Wrote {RESULTS}")


if __name__ == "__main__":
    main()
