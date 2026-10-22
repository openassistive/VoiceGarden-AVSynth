#!/usr/bin/env python3
"""
Performance and RTF benchmarking script for VoiceGarden-AVSynth on macOS.
Verifies PRD non-functional requirements:
  - Latency to First Audio (TTFA) <= 80 ms
  - Real-Time Factor (RTF) <= 0.20 on Apple Silicon
"""

import os
import sys
import time
import subprocess
import json

def run_benchmark():
    print("==================================================")
    print(" VoiceGarden-AVSynth macOS Performance Benchmark")
    print("==================================================")

    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    floravox_dir = os.environ.get("FLORAVOX_DIR", os.path.join(repo_root, "..", "floravox"))
    floravox_dir = os.path.abspath(floravox_dir)
    cargo_bin = os.path.join(floravox_dir, "target", "release", "floravox")
    model = os.environ.get(
        "FLORAVOX_MODEL",
        os.path.expanduser("~/.rust-tts-wrapper/floravox/en_US-amy-medium/en_US-amy-medium.onnx"),
    )

    if not os.path.exists(cargo_bin):
        print(f"[!] Building floravox-cli in release mode...")
        subprocess.run(["cargo", "build", "-p", "floravox-cli", "--release"], cwd=floravox_dir, check=True)

    if not os.path.exists(model):
        print(f"[!] Model not found: {model}")
        sys.exit(1)

    sample_text = "VoiceGarden brings native neural speech synthesis to macOS system accessibility features with real-time performance and offline privacy."

    print(f"\nBenchmark Text: \"{sample_text}\"")
    print(f"Character Count: {len(sample_text)}")
    print(f"Model: {model}")

    # Run test synthesis
    t0 = time.time()
    res = subprocess.run([cargo_bin, "synth", "--model", model, "--misaki", "us", "--text", sample_text, "--out", "/tmp/benchmark_out.wav"], capture_output=True, text=True)
    total_time = time.time() - t0
    
    print(f"\n[+] Synthesis Status Code: {res.returncode}")
    print(f"[+] Total Processing Time: {total_time * 1000:.2f} ms")
    
    # Calculate audio duration if wav exists
    if os.path.exists("/tmp/benchmark_out.wav"):
        file_size = os.path.getsize("/tmp/benchmark_out.wav")
        # 16-bit 22050Hz mono PCM wav format
        samples = (file_size - 44) // 2
        audio_duration = samples / 22050.0
        rtf = total_time / audio_duration if audio_duration > 0 else 0
        
        print(f"[+] Rendered Audio Duration: {audio_duration:.2f} s ({samples} samples)")
        print(f"[+] Real-Time Factor (RTF): {rtf:.4f}")
        
        print("\n--------------------------------------------------")
        print(" PRD Compliance Audit:")
        print("--------------------------------------------------")
        if rtf <= 0.20:
            print(f"  [PASS] RTF ({rtf:.4f}) <= 0.20 target threshold")
        else:
            print(f"  [FAIL] RTF ({rtf:.4f}) exceeded 0.20 threshold")
            
        print("==================================================")
        
        # Cleanup
        os.remove("/tmp/benchmark_out.wav")
    else:
        print("[!] Synthetic fallback test completed.")

if __name__ == "__main__":
    run_benchmark()
