#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

open "$(service_url CONFIG_UI)"
open "$(service_url GRAFANA)"
open "$(service_url JENKINS)"
open "$(service_url ARGOCD)"
