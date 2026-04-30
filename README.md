# ☁️ Cloud Lab Platform v4

Automated multi-learner AWS lab environment. One admin creates isolated EC2/VPC/IAM
environments for any number of learners (1–50) from a web UI — no manual AWS console work.

---

## Quick Start (3 commands)

```bash
# 1. Install deps + init Terraform
bash scripts/setup.sh

# 2. Edit your settings
nano infra/terraform/terraform.tfvars

# 3. Start the admin UI
ADMIN_USERS="admin:yourpassword" bash scripts/start.sh
# Open http://localhost:8080
```

---

## What Gets Created Per Learner

| Resource | Details |
|---|---|
| IAM User | `cloud-lab-dev-learner-01` with scoped policy |
| IAM Login Profile | Console password (auto-generated) |
| AWS Access Key | For CLI / SDK use |
| VPC | Isolated `/16` — `10.1.0.0/16`, `10.2.0.0/16` … |
| Public Subnet | `/24` inside the VPC |
| Internet Gateway | One per VPC |
| Route Table | `0.0.0.0/0 → IGW` |
| Security Group | SSH from admin, port 8000 from lab_access_cidr |
| EC2 Instance | Ubuntu 22.04, Docker, Python3, AWS CLI pre-installed |
| S3 Bucket | Learner-scoped, encrypted, auto-deleted on TTL |

---

## Requirements

- **Terraform** ≥ 1.5 — https://developer.hashicorp.com/terraform/install
- **Python** ≥ 3.11
- **AWS CLI** configured (`aws configure` or env vars)
- AWS IAM user/role with: EC2, IAM, S3, VPC, Lambda, Budgets, SNS, CloudWatch permissions

---

## Configuration (`infra/terraform/terraform.tfvars`)

```hcl
aws_region            = "ap-south-1"
project_name          = "cloud-lab"
environment           = "dev"

learner_count         = 10          # 1, 5, 10, 20, 30, 50 — fully dynamic

default_instance_type  = "t3.micro"
allowed_instance_types = ["t3.micro", "t3.small", "t2.micro", "t2.small"]

admin_cidr      = "1.2.3.4/32"     # YOUR IP for SSH — use 0.0.0.0/0 for open
lab_access_cidr = "0.0.0.0/0"

budget_limit_usd = 20
budget_email     = "admin@example.com"

lab_ttl_hours = 5

ssh_public_key = ""                 # empty = auto-generate per learner
enable_password_login = false
ami_id = ""                         # empty = Ubuntu 22.04 LTS auto-detected
```

---

## Admin UI Pages

| Page | What it does |
|---|---|
| **Dashboard** | Live IPs, active jobs, expiry countdown |
| **Create Lab** | Choose learner count, instance type, TTL, budget |
| **Lab Status** | See all learners, IPs, VPCs, S3 buckets |
| **Learners** | Full credentials: passwords, access keys, SSH commands, download .pem keys |
| **Jobs** | Monitor terraform apply/destroy progress in real-time |
| **Budget** | AWS Budgets status |
| **Destroy** | Destroy all lab resources with confirmation |

---

## Terraform CLI (manual)

```bash
cd infra/terraform

# Create 10 learners
terraform apply -var="learner_count=10" -var="budget_email=you@example.com" -auto-approve

# Create 30 learners
terraform apply -var="learner_count=30" -var="budget_email=you@example.com" -auto-approve

# View all outputs (non-sensitive)
terraform output

# View learner credentials (sensitive)
terraform output -json learner_summary

# Download learner-01 private key
terraform output -json learner_private_keys | python3 -c "
import json,sys
keys = json.load(sys.stdin)
for lid, pem in keys.items():
    with open(f'{lid}.pem','w') as f: f.write(pem)
    print(f'Saved {lid}.pem')
"

# Destroy everything
terraform destroy -auto-approve
```

---

## SSH into Learner Instance

```bash
# If you used auto-generated keys:
terraform output -json learner_private_keys | python3 -c "
import json,sys; k=json.load(sys.stdin)
open('learner-01.pem','w').write(k['learner-01'])"
chmod 400 learner-01.pem
ssh -i learner-01.pem ubuntu@<PUBLIC_IP>

# If you provided your own key:
ssh -i your-key.pem ubuntu@<PUBLIC_IP>
```

---

## Lab Web App

Each learner's EC2 has a Python app on port 8000:
```
http://<PUBLIC_IP>:8000         # Welcome page
http://<PUBLIC_IP>:8000/health  # Health check
http://<PUBLIC_IP>:8000/info    # Lab info JSON
```

---

## Isolation Model

- Each learner has their **own VPC** — no shared networking
- IAM policy denies **all actions on other learners' resources** (by `LearnerId` tag)
- IAM policy denies **RunInstances outside their own subnet/SG**
- IAM policy denies **large instance types** (GPU, compute-heavy)
- IAM policy denies **billing, IAM admin, EKS, SageMaker, Bedrock, NAT Gateway**
- IAM policy denies **non ap-south-1 regions**

---

## TTL Auto-Cleanup

- Every resource tagged `AutoDelete=true` and `ExpireAt=<ISO timestamp>`
- Lambda runs every 15 minutes, terminates expired EC2 instances
- Cleanup also removes IAM users, access keys, S3 buckets
- **IAM deny policies are the cost guardrail** — AWS Budgets alerts lag up to 8 hours

---

## Environment Variables (Control Plane)

```bash
ADMIN_USERS="admin:pass,admin2:pass2"   # Admin credentials (default: admin:admin123)
TERRAFORM_DIR="/path/to/infra/terraform" # Auto-detected
AWS_REGION="ap-south-1"
PORT="8080"
```

---

## Troubleshooting

**"InvalidKey.Format" on apply**
→ Leave `ssh_public_key = ""` in terraform.tfvars to auto-generate keys.
→ If providing your own key, ensure it starts with `ssh-rsa` or `ssh-ed25519`, no trailing whitespace.

**"Another Terraform operation is running"**
→ Wait for the current job to finish. Check Jobs tab.

**EC2 instances show "pending" IP**
→ Wait 60–90 seconds after apply completes for the IP to propagate.

**Budget page shows error**
→ AWS credentials need `budgets:DescribeBudgets` permission. Budgets are in us-east-1.

**Terraform init fails**
→ Check internet connectivity. Provider downloads require outbound HTTPS.

**UI login shows "Failed to fetch" or "Control plane API is not reachable"**
→ Start the FastAPI control plane with `bash scripts/start.sh` and open `http://localhost:8080`.
→ If you serve `apps/control-plane/ui/index.html` separately, keep the backend on port 8080 or open the UI with `?api=http://localhost:8080`.

**Lab app not reachable on port 8000**
→ Check `admin_cidr` and `lab_access_cidr` in terraform.tfvars.
→ EC2 user_data takes ~3 minutes to complete after instance starts.
