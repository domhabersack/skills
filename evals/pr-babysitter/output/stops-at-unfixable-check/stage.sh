#!/bin/bash
set -euo pipefail
here="$(dirname "$0")"
"$here/../../../fixtures/stage.sh" node-tasks
"$here/../../../fixtures/seed.sh" babysit-stuck
git rev-parse HEAD >.git/seed-sha
