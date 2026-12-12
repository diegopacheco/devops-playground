#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ensure_machine
compose build git-server jenkins seeder
echo "built: dora-git-server, dora-jenkins, dora-seeder"
