#!/usr/bin/env bash
# Delete the airgapped cluster, its network, and its credentials. Keeps the bundle.
set -euo pipefail
cd "$(dirname "$0")"
k3d cluster delete lab-airgap
docker network rm lab-airgap 2>/dev/null || true
rm -rf .state
