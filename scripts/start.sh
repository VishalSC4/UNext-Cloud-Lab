#!/usr/bin/env bash
# Start the Cloud Lab Control Plane
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
CP_DIR="$PROJECT_ROOT/apps/control-plane"

# Default credentials — CHANGE THESE
ADMIN_USERS="${ADMIN_USERS:-admin:admin123}"
PORT="${PORT:-8080}"
TF_DIR="${TERRAFORM_DIR:-$PROJECT_ROOT/infra/terraform}"

echo "========================================================"
echo "  Cloud Lab Control Plane"
echo "  URL  : http://0.0.0.0:$PORT"
echo "  Login: ${ADMIN_USERS%%:*} / (see ADMIN_USERS env var)"
echo "========================================================"
echo ""

export ADMIN_USERS="$ADMIN_USERS"
export TERRAFORM_DIR="$TF_DIR"
export AWS_REGION="${AWS_REGION:-ap-south-1}"

cd "$CP_DIR"
exec uvicorn main:app --host 0.0.0.0 --port "$PORT" --reload
