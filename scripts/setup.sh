#!/usr/bin/env bash
# =============================================================================
# Cloud Lab Platform v4 — One-Shot Setup Script
# Run this ONCE on your admin machine after unzipping.
# =============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
info()  { echo -e "${CYAN}[INFO]${NC}  $*"; }
ok()    { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()   { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"

echo ""
echo "========================================================"
echo "  Cloud Lab Platform v4 — Setup"
echo "========================================================"
echo ""

# ── Check required tools ──────────────────────────────────────────────────────
info "Checking required tools..."

for tool in python3 pip3 aws terraform; do
  if command -v "$tool" &>/dev/null; then
    ok "$tool found: $(command -v $tool)"
  else
    warn "$tool NOT found"
    if [ "$tool" = "terraform" ]; then
      warn "Install Terraform: https://developer.hashicorp.com/terraform/install"
    elif [ "$tool" = "aws" ]; then
      warn "Install AWS CLI:   https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
    fi
  fi
done

# ── Check AWS credentials ─────────────────────────────────────────────────────
info "Checking AWS credentials..."
if aws sts get-caller-identity &>/dev/null; then
  ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
  ok "AWS credentials valid. Account: $ACCOUNT"
else
  die "AWS credentials not configured. Run: aws configure\nOr set: AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_DEFAULT_REGION"
fi

# ── Python dependencies ───────────────────────────────────────────────────────
info "Installing Python dependencies..."
cd "$PROJECT_ROOT/apps/control-plane"
pip3 install -r requirements.txt -q
ok "Python dependencies installed"

# ── Copy tfvars example ───────────────────────────────────────────────────────
TF_DIR="$PROJECT_ROOT/infra/terraform"
if [ ! -f "$TF_DIR/terraform.tfvars" ]; then
  cp "$TF_DIR/terraform.tfvars.example" "$TF_DIR/terraform.tfvars"
  warn "Copied terraform.tfvars.example → terraform.tfvars"
  warn "EDIT $TF_DIR/terraform.tfvars before running terraform apply"
else
  ok "terraform.tfvars already exists"
fi

# ── Terraform init ────────────────────────────────────────────────────────────
info "Running terraform init..."
cd "$TF_DIR"
terraform init -no-color -upgrade
ok "Terraform initialized"

echo ""
echo "========================================================"
echo "  Setup Complete!"
echo ""
echo "  Next steps:"
echo "  1. Edit infra/terraform/terraform.tfvars"
echo "  2. Start the control plane:"
echo "       cd apps/control-plane"
echo "       ADMIN_USERS=\"admin:yourpassword\" uvicorn main:app --host 0.0.0.0 --port 8080"
echo "  3. Open browser: http://localhost:8080"
echo "  4. Login with your admin credentials"
echo "  5. Click 'Create Lab' and fill in the form"
echo "========================================================"
echo ""
