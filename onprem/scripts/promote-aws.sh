#!/usr/bin/env bash
# onprem/scripts/promote-aws.sh - release the image that runs on-prem to AWS ECS, unchanged: the same digest,
# copied with its signature, SBOM and provenance, then deployed. ECS asks the admission hook before it starts it.
set -euo pipefail
cd "$(dirname "$0")/../.."
exec bash onprem/scripts/aws-demo.sh deploy
