#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/libreshot-upward.XXXXXX")
trap 'rm -rf "$work"' EXIT
source_dir=LibreShot/LibreShot/Core/LongCapture
xcrun swiftc -parse-as-library -O \
  "$source_dir"/LongCapture{Types,ImageSampling,OverlapMatcher,SeamVerifier,MotionEvidence,DocumentStore,Engine}.swift \
  tests/diagnostics/LongCaptureUpwardProbe.swift -o "$work/probe"
"$work/probe" "$@"
