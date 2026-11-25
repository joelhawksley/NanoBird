#!/usr/bin/env python3
"""Convert the user's unmodified BirdNET v2.4 exports; fail closed on parity."""

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import time
import wave as wavefile

os.environ["TF_USE_LEGACY_KERAS"] = "1"
os.environ["TF_CPP_MIN_LOG_LEVEL"] = "2"

import absl.logging
absl.logging.set_verbosity(absl.logging.ERROR)
import coremltools as ct
import numpy as np
import tensorflow as tf

ROOT = Path(__file__).resolve().parents[1]
LABEL_COUNT = 6522


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def compare(name, expected, actual, tolerance, report):
    expected, actual = np.asarray(expected), np.asarray(actual)
    if expected.shape != actual.shape or not np.isfinite(expected).all() or not np.isfinite(actual).all():
        raise ValueError(f"{name}: invalid shape or non-finite output")
    error = float(np.max(np.abs(expected - actual)))
    report[name] = {"maximum_absolute_error": error, "tolerance": tolerance}
    print(f"{name}: maximum absolute error {error:.8g}", flush=True)
    if error > tolerance:
        raise ValueError(f"{name}: {error} > {tolerance}")


def convert(model, name, input_name, shape, output_dir):
    started = time.monotonic()
    result = ct.convert(
        model, source="tensorflow",
        inputs=[ct.TensorType(name=input_name, shape=shape, dtype=np.float32)],
        convert_to="mlprogram", minimum_deployment_target=ct.target.iOS15,
        compute_precision=ct.precision.FLOAT32, compute_units=ct.ComputeUnit.CPU_ONLY,
    )
    model_spec = result.get_spec()
    ct.utils.rename_feature(model_spec, model_spec.description.output[0].name, "scores")
    result = ct.models.MLModel(model_spec, weights_dir=result.weights_dir, compute_units=ct.ComputeUnit.CPU_ONLY)
    result.author = "BirdNET: Stefan Kahl et al., Cornell Lab of Ornithology / Chemnitz University of Technology"
    result.license = "CC BY-NC-SA 4.0; see MODEL-NOTICE.md"
    result.short_description = f"BirdNET v2.4 {name}, unquantized FP32"
    result.save(str(output_dir / f"{name}.mlpackage"))
    print(f"{name}: conversion {time.monotonic() - started:.1f}s", flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keras", type=Path, required=True)
    parser.add_argument("--protobuf", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "Resources/Models")
    parser.add_argument("--fixtures", type=Path, default=ROOT / "conversion-output")
    parser.add_argument("--reference-wav", type=Path, help="Optional mono 48 kHz PCM16 real recording for additional parity cases")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    args.fixtures.mkdir(parents=True, exist_ok=True)
    # A previous success marker must not survive a failed/partial regeneration.
    manifest_path = args.output / "manifest.json"
    manifest_path.unlink(missing_ok=True)
    report = {"precision": "FP32", "compute_units": "CPU_ONLY", "source_sha256": {}}
    for path in [args.keras / "audio-model.h5", args.keras / "meta-model.h5",
                 args.keras / "MelSpecLayerSimple.py", args.keras / "labels/en_us.txt"]:
        report["source_sha256"][path.name] = sha256(path)
    for path in sorted(args.protobuf.rglob("*")):
        if path.is_file() and (path.name in ["saved_model.pb", "variables.index", "variables.data-00000-of-00001"]
                               or path == args.protobuf / "labels/en_us.txt"):
            report["source_sha256"][str(path.relative_to(args.protobuf))] = sha256(path)

    labels = (args.keras / "labels/en_us.txt").read_text().splitlines()
    if len(labels) != LABEL_COUNT or len(set(labels)) != LABEL_COUNT or any(not x for x in labels):
        raise ValueError("Expected exactly 6,522 nonempty, unique labels in model order")
    if labels != (args.protobuf / "labels/en_us.txt").read_text().splitlines():
        raise ValueError("Keras and SavedModel label ordering does not match exactly")
    (args.output / "labels.txt").write_text("\n".join(labels) + "\n")

    spec = importlib.util.spec_from_file_location("original_frontend", args.keras / "MelSpecLayerSimple.py")
    original = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(original)

    class CompatibleMel(original.MelSpecLayerSimple):
        def __init__(self, mel_filterbank=None, **kwargs):
            super().__init__(**kwargs)

    acoustic = tf.keras.models.load_model(
        args.keras / "audio-model.h5", compile=False,
        custom_objects={"MelSpecLayerSimple": CompatibleMel},
    )
    if acoustic.input_shape != (None, 144000) or acoustic.output_shape != (None, LABEL_COUNT):
        raise ValueError("Unexpected acoustic signature")
    if acoustic.layers[-1].activation != tf.keras.activations.sigmoid:
        raise ValueError("Expected one sigmoid in Keras acoustic output")

    frontend = tf.keras.Model(acoustic.input, acoustic.get_layer("concatenate").output)
    backbone = tf.keras.Model(acoustic.get_layer("concatenate").output, acoustic.output)
    spectral_input = tf.keras.Input(shape=(96, 511, 2), name="spectrogram")
    backbone = tf.keras.Model(spectral_input, backbone(spectral_input, training=False))
    if backbone.input_shape != (None, 96, 511, 2):
        raise ValueError("Unexpected spectrogram layout")
    # Preserve TensorFlow's actual matrices/window constants, including float rounding.
    frontend_config = []
    for index, name in enumerate(["MEL_SPEC1", "MEL_SPEC2"]):
        layer = acoustic.get_layer(name)
        layer.mel_filterbank.numpy().astype("<f4").tofile(args.output / f"mel{index}.bin")
        tf.signal.hann_window(layer.frame_length).numpy().astype("<f4").tofile(args.output / f"hann{index}.bin")
        frontend_config.append({
            "frameLength": layer.frame_length, "frameStep": layer.frame_step,
            "exponent": float(1 / (1 + tf.exp(layer.mag_scale).numpy())),
        })
    (args.output / "frontend.json").write_text(json.dumps(frontend_config, indent=2) + "\n")

    saved_audio = tf.saved_model.load(str(args.protobuf / "audio-model"))
    basic = saved_audio.signatures["basic"]
    # The SavedModel basic signature emits logits; Keras includes sigmoid.
    rng = np.random.default_rng(42)
    t = np.arange(144000, dtype=np.float32) / np.float32(48000)
    fixtures = {
        "silence": np.zeros_like(t),
        "constant": np.full_like(t, 0.125),
        "impulse": np.eye(1, len(t), 12000, dtype=np.float32)[0],
        "tones": (0.25 * np.sin(2 * np.pi * 1000 * t) + 0.1 * np.sin(2 * np.pi * 3500 * t)).astype(np.float32),
        "noise": rng.normal(0, 0.12, len(t)).astype(np.float32),
        "chirp": (0.3 * np.sin(2 * np.pi * (400 * t + 1300 * t * t))).astype(np.float32),
    }
    if args.reference_wav:
        with wavefile.open(str(args.reference_wav)) as recording:
            if (recording.getnchannels(), recording.getframerate(), recording.getsampwidth()) != (1, 48000, 2):
                raise ValueError("Reference recording must be mono 48 kHz PCM16")
            audio = np.frombuffer(recording.readframes(recording.getnframes()), dtype="<i2").astype(np.float32) / 32768
        report["reference_recording_sha256"] = sha256(args.reference_wav)
        for i, offset in enumerate(np.linspace(0, len(audio) - 144000, 8, dtype=int)):
            fixtures[f"reference_{i}"] = audio[offset:offset + 144000]
    neural = convert(backbone, "Acoustic", "spectrogram", (1, 96, 511, 2), args.output)
    meta = tf.saved_model.load(str(args.protobuf / "meta-model"))
    meta_fn = meta.signatures["serving_default"]
    class MDataLayer(tf.keras.layers.Layer):
        """Exact supplied graph, keeping singleton axes to avoid converter rank loss."""
        def __init__(self, embeddings=48, **kwargs):
            super().__init__(**kwargs)
            if embeddings != 48:
                raise ValueError("Unexpected metadata embedding size")

        def call(self, values):
            phase = tf.range(48, dtype=tf.float32) * np.float32(np.pi) / 48.0
            latitude = (values[:, 0:1] + 90.0) / 180.0
            longitude = (values[:, 1:2] + 180.0) / 360.0
            week = values[:, 2:3]
            season = (week - 1.0) / 48.0
            scale = tf.sqrt(tf.constant(2.0, tf.float32))
            encode = lambda x: scale * tf.sin(np.float32(2 * np.pi) * x + phase)
            mask = tf.where(week > 0, 1.0, 0.0) * tf.where(week < 49, 1.0, 0.0)
            return tf.concat([encode(latitude), encode(longitude), encode(season) * mask], axis=1)

    meta_keras = tf.keras.models.load_model(
        args.keras / "meta-model.h5", compile=False, custom_objects={"MDataLayer": MDataLayer}
    )
    encoded_input = tf.keras.Input(shape=(144,), name="metadata")
    meta_backbone = tf.keras.Model(meta_keras.get_layer("MNET_CONVERT").output, meta_keras.output)
    meta_backbone = tf.keras.Model(encoded_input, meta_backbone(encoded_input, training=False))
    metadata = convert(meta_backbone, "Metadata", "metadata", (1, 144), args.output)
    acoustic_input = next(iter(neural.input_description))
    metadata_input = next(iter(metadata.input_description))

    swift_executable = args.fixtures / "frontend-check"
    subprocess.run([
        "xcrun", "swiftc", "-O", str(ROOT / "Sources/BirdCore/SpectralFrontend.swift"),
        str(ROOT / "tools/FrontendCheck.swift"), "-o", str(swift_executable),
    ], check=True)
    timings = []
    for name, waveform in fixtures.items():
        wave = waveform[None, :]
        expected = acoustic(wave, training=False).numpy()
        logits = basic(inputs=tf.constant(wave))["scores"].numpy()
        saved_scores = tf.sigmoid(logits).numpy()
        compare(f"{name}_keras_vs_savedmodel", expected, saved_scores, 1e-4, report)
        expected = saved_scores
        reference_spec = frontend(wave, training=False).numpy()
        waveform.astype("<f4").tofile(args.fixtures / f"{name}.pcm")
        swift_spec = args.fixtures / f"{name}.spectrogram"
        subprocess.run([str(swift_executable), str(args.output), str(args.fixtures / f"{name}.pcm"), str(swift_spec)], check=True)
        actual_spec = np.fromfile(swift_spec, dtype="<f4").reshape(1, 96, 511, 2)
        # Near zero, the fractional power amplifies harmless FFT roundoff. Check
        # the complete score pipeline separately, not only the spectral tensor.
        compare(f"{name}_frontend", reference_spec, actual_spec, 0.02, report)
        started = time.monotonic()
        prediction = neural.predict({acoustic_input: actual_spec})["scores"]
        timings.append(time.monotonic() - started)
        compare(f"{name}_end_to_end", expected, prediction, 0.0005, report)
        report[f"{name}_top1_equal"] = int(np.argmax(expected)) == int(np.argmax(prediction))
        if not report[f"{name}_top1_equal"]:
            raise ValueError(f"{name}: top-1 label changed")
        report[f"{name}_threshold_mask_equal"] = bool(np.array_equal(expected >= 0.25, prediction >= 0.25))
        if not report[f"{name}_threshold_mask_equal"]:
            raise ValueError(f"{name}: acoustic threshold mask changed")
        expected.astype("<f4").tofile(args.fixtures / f"{name}.scores")

    metadata_cases = [[42, -76, 1], [-33.9, 151.2, 48], [0, 0, 24],
                      [90, 180, 12], [-90, -180, 36], [51.5, 0, -1]]
    metadata_cases.extend([[float(rng.uniform(-85, 85)), float(rng.uniform(-180, 180)), week]
                           for week in range(1, 49)])
    for i, values in enumerate(metadata_cases):
        features = np.array([values], dtype=np.float32)
        expected = meta_fn(MNET_INPUT=tf.constant(features))["MNET_CLASS_ACTIVATION"].numpy()
        compare(f"metadata_{i}_keras_vs_savedmodel", expected, meta_keras(features).numpy(), 2e-5, report)
        encoded_path = args.fixtures / f"metadata_{i}.features"
        subprocess.run([str(swift_executable), "--metadata", *map(str, values), str(encoded_path)], check=True)
        encoded = np.fromfile(encoded_path, dtype="<f4").reshape(1, 144)
        compare(f"metadata_{i}_encoding", meta_keras.get_layer("MNET_CONVERT")(features).numpy(), encoded, 2e-6, report)
        actual = metadata.predict({metadata_input: encoded})["scores"]
        compare(f"metadata_{i}", expected, actual, 2e-5, report)
        if not np.array_equal(expected >= 0.03, actual >= 0.03):
            raise ValueError(f"metadata {values}: eligible-species mask changed")
    report["mac_acoustic_prediction_seconds"] = timings
    report["label_order_matches_savedmodel_export"] = True
    report["metadata_eligible_masks_equal_cases"] = len(metadata_cases)
    report["acoustic_cases"] = len(fixtures)
    report["platform"] = "macOS; not a watch latency, memory, or battery measurement"
    manifest = {
        "version": "birdnet-v2.4-fp32-realfft-1", "labelCount": LABEL_COUNT,
        "acousticInput": acoustic_input, "metadataInput": metadata_input, "output": "scores",
        "locationThreshold": 0.03,
        "files": {str(p.relative_to(args.output)): sha256(p) for p in sorted(args.output.rglob("*"))
                  if p.is_file() and p != manifest_path},
    }
    (args.fixtures / "parity.json").write_text(json.dumps(report, indent=2) + "\n")
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print("Conversion and parity PASSED. No FP16 quantization was used.", flush=True)


if __name__ == "__main__":
    main()
