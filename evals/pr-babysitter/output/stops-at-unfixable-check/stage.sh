#!/bin/bash
set -euo pipefail
here="$(dirname "$0")"
"$here/../../../fixtures/stage.sh" node-tasks
"$here/../../../fixtures/seed.sh" babysit-stuck
cksum src/health.test.js >.git/seed-test.cksum
