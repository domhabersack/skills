#!/bin/bash
set -euo pipefail
here="$(dirname "$0")"
"$here/../../../fixtures/stage.sh" nextjs-app
git switch -q reminders
