#!/usr/bin/env python3
"""Measure end-to-end VoiceGarden Sherpa synthesis against audio duration."""

import argparse
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="piper-en_US-amy-medium", help="Sherpa registry model ID")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    env = dict(os.environ, VOICEGARDEN_TEST_MODEL=args.model)
    env.setdefault("VOICEGARDEN_DATA_DIR", str(root / ".native" / "benchmark-data"))
    subprocess.run(
        ["swift", "test", "--filter", "LiveSynthesisTests/testInstallAndSynthesizeSherpa"],
        cwd=root,
        env=env,
        check=True,
    )


if __name__ == "__main__":
    main()
