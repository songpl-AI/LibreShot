#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/libreshot-line.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
if [[ "${1:-}" == "--ui" ]]; then
  bash tests/compile-checks.sh "$task_directory/checks" tests/LineAnnotationUIChecks.swift
else
  bash tests/compile-checks.sh "$task_directory/checks" \
    LibreShot/Core/PinnedImageWindowController.swift tests/LineAnnotationChecks.swift
fi
"$task_directory/checks"
