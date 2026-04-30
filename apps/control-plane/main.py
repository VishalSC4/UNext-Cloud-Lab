"""
Cloud Lab Control Plane v4 — FastAPI Backend
============================================

Startup:
  cd apps/control-plane
  pip install -r requirements.txt
  ADMIN_USERS="admin:yourpassword" uvicorn main:app --host 0.0.0.0 --port 8080

Environment variables:
  ADMIN_USERS      "admin:pass,admin2:pass2"   (default: admin:admin123)
  TERRAFORM_DIR    path to infra/terraform     (auto-detected from file location)
  AWS_REGION       default ap-south-1
"""

import asyncio
import json
import logging
import os
import secrets
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

import boto3
from botocore.exceptions import ClientError, NoCredentialsError
from fastapi import FastAPI, HTTPException, Request, BackgroundTasks
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse
from pydantic import BaseModel, Field, field_validator

# ── Logging ───────────────────────────────────────────────────────────────────
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s – %(message)s",
)
log = logging.getLogger("cloud-lab")

# ── Paths ─────────────────────────────────────────────────────────────────────
BASE_DIR = Path(__file__).resolve().parent

# Resolve terraform directory — try multiple locations
_tf_search = [
    os.environ.get("TERRAFORM_DIR", ""),
    str(BASE_DIR / ".." / ".." / "infra" / "terraform"),
    str(Path.cwd() / "infra" / "terraform"),
    "/opt/cloud-lab/infra/terraform",
]
TERRAFORM_DIR = next(
    (Path(p).resolve() for p in _tf_search if p and Path(p).exists()),
    (BASE_DIR / ".." / ".." / "infra" / "terraform").resolve(),
)
log.info("Terraform directory: %s  (exists=%s)", TERRAFORM_DIR, TERRAFORM_DIR.exists())

AWS_REGION = os.environ.get("AWS_REGION", "ap-south-1")

# ── Admin credentials ─────────────────────────────────────────────────────────
_raw = os.environ.get("ADMIN_USERS", "admin:admin123")
ADMINS: dict[str, str] = {}
for pair in _raw.split(","):
    if ":" in pair:
        u, p = pair.split(":", 1)
        ADMINS[u.strip()] = p.strip()
log.info("Admin users: %s", list(ADMINS.keys()))

# ── In-memory state ───────────────────────────────────────────────────────────
sessions: dict[str, dict] = {}
jobs: dict[str, dict] = {}
_TF_LOCK = asyncio.Lock()

# ── App ───────────────────────────────────────────────────────────────────────
app = FastAPI(title="Cloud Lab Control Plane", version="4.0.0")
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)

# ── Models ────────────────────────────────────────────────────────────────────

class LoginReq(BaseModel):
    username: str
    password: str

class LabCreateReq(BaseModel):
    learner_count: int          = Field(3, ge=1, le=50)
    lab_ttl_hours: int          = Field(5, ge=1, le=72)
    admin_cidr: str             = Field("0.0.0.0/0")
    lab_access_cidr: str        = Field("0.0.0.0/0")
    budget_email: str
    budget_limit_usd: float     = Field(20.0, gt=0)
    enable_password_login: bool = False
    ssh_public_key: str         = ""
    instance_type: str          = "t3.micro"

    @field_validator("instance_type")
    @classmethod
    def _check_itype(cls, v: str) -> str:
        ok = ["t3.micro", "t3.small", "t2.micro", "t2.small", "t3.medium"]
        if v not in ok:
            raise ValueError(f"instance_type must be one of {ok}")
        return v

class LabDestroyReq(BaseModel):
    confirm: bool

class EC2ActionReq(BaseModel):
    action: str
    learner_ids: Optional[list[str]] = None

# ── Helpers ───────────────────────────────────────────────────────────────────

def _now() -> str:
    return datetime.now(timezone.utc).isoformat()

def _job_id(prefix: str) -> str:
    ts = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
    return f"{prefix}-{ts}-{secrets.token_hex(3)}"

def _bearer(req: Request) -> Optional[str]:
    h = req.headers.get("Authorization", "")
    return h[7:].strip() if h.lower().startswith("bearer ") else None

def _require_auth(req: Request) -> str:
    tok = _bearer(req)
    if tok and tok in sessions:
        return sessions[tok]["username"]
    raise HTTPException(401, "Unauthorized — please log in")

def _run_tf(cmd: list[str], timeout: int = 3600) -> tuple[int, str, str]:
    log.info("TF► %s", " ".join(cmd))
    env = {**os.environ, "TF_IN_AUTOMATION": "1", "TF_CLI_ARGS": ""}
    r = subprocess.run(
        cmd,
        cwd=str(TERRAFORM_DIR),
        capture_output=True,
        text=True,
        timeout=timeout,
        env=env,
    )
    return r.returncode, r.stdout, r.stderr

def _tf_output(name: str):
    """Get a single terraform output value (handles sensitive outputs)."""
    rc, out, _ = _run_tf(["terraform", "output", "-json", name])
    if rc != 0 or not out.strip():
        return None
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        return None

def _tf_all_outputs() -> dict:
    """Get all terraform outputs."""
    rc, out, _ = _run_tf(["terraform", "output", "-json"])
    if rc != 0 or not out.strip():
        return {}
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        return {}

def _cleanup_lab_vpc_extras() -> str:
    """Best-effort cleanup for learner-created resources before terraform destroy."""
    summary = _tf_output("learner_summary") or {}
    vpc_map = _tf_output("learner_vpc_ids") or {}
    s3_map = _tf_output("learner_s3_buckets") or {}
    managed_instances = {
        v for v in (_tf_output("learner_instance_ids") or {}).values()
        if v and v != "pending"
    }
    managed_vpcs = {v for v in vpc_map.values() if v and v != "pending"}
    managed_subnets = {
        data.get("subnet_id")
        for data in summary.values()
        if isinstance(data, dict) and data.get("subnet_id")
    }
    managed_sgs = {
        data.get("security_group_id")
        for data in summary.values()
        if isinstance(data, dict) and data.get("security_group_id")
    }
    learner_ids = set(summary.keys()) or set(vpc_map.keys()) or set(s3_map.keys())
    usernames = [
        data.get("username") for data in summary.values()
        if isinstance(data, dict) and data.get("username")
    ]
    name_prefix = None
    if usernames and learner_ids:
        sample_id = sorted(learner_ids)[0]
        sample_user = usernames[0]
        suffix = f"-{sample_id}"
        if sample_user.endswith(suffix):
            name_prefix = sample_user[:-len(suffix)]

    if not learner_ids and not managed_vpcs:
        return "No Terraform learner outputs found; skipped pre-destroy cleanup.\n"

    ec2 = boto3.client("ec2", region_name=AWS_REGION)
    rds = boto3.client("rds", region_name=AWS_REGION)
    s3 = boto3.client("s3", region_name=AWS_REGION)
    lines = ["Pre-destroy learner cleanup started."]

    def tags_to_dict(tags):
        return {t.get("Key"): t.get("Value") for t in tags or []}

    def belongs_to_lab(tags, name=""):
        tag_map = tags_to_dict(tags)
        lid = tag_map.get("LearnerId")
        if lid in learner_ids:
            return True
        return bool(name_prefix and name.startswith(f"{name_prefix}-learner-"))

    # RDS can keep subnets/security groups/VPCs busy, so remove it first.
    deleted_dbs = []
    try:
        for page in rds.get_paginator("describe_db_instances").paginate():
            for db in page.get("DBInstances", []):
                arn = db.get("DBInstanceArn")
                dbid = db.get("DBInstanceIdentifier", "")
                tags = rds.list_tags_for_resource(ResourceName=arn).get("TagList", []) if arn else []
                subnet_vpc = (((db.get("DBSubnetGroup") or {}).get("VpcId")) or "")
                if subnet_vpc in managed_vpcs or belongs_to_lab(tags, dbid):
                    rds.delete_db_instance(
                        DBInstanceIdentifier=dbid,
                        SkipFinalSnapshot=True,
                        DeleteAutomatedBackups=True,
                    )
                    deleted_dbs.append(dbid)
        if deleted_dbs:
            lines.append(f"Deleting RDS DB instances: {', '.join(deleted_dbs)}")
            for dbid in deleted_dbs:
                rds.get_waiter("db_instance_deleted").wait(
                    DBInstanceIdentifier=dbid,
                    WaiterConfig={"Delay": 30, "MaxAttempts": 40},
                )
        else:
            lines.append("No learner-created RDS DB instances found.")
    except ClientError as e:
        lines.append(f"RDS cleanup warning: {e}")

    # Terminate learner-created EC2 instances. Terraform destroys managed ones.
    vpcs_to_scan = set(managed_vpcs)
    try:
        tagged_vpcs = ec2.describe_vpcs(
            Filters=[{"Name": "tag:LearnerId", "Values": sorted(learner_ids)}]
        )
        vpcs_to_scan.update(v["VpcId"] for v in tagged_vpcs.get("Vpcs", []))
    except ClientError as e:
        lines.append(f"Tagged VPC lookup warning: {e}")

    if vpcs_to_scan:
        resp = ec2.describe_instances(
            Filters=[
                {"Name": "vpc-id", "Values": sorted(vpcs_to_scan)},
                {"Name": "instance-state-name", "Values": ["pending", "running", "stopping", "stopped"]},
            ]
        )
        extra_instances = [
            inst["InstanceId"]
            for res in resp.get("Reservations", [])
            for inst in res.get("Instances", [])
            if inst.get("InstanceId") not in managed_instances
        ]
        if extra_instances:
            lines.append(f"Terminating learner-created EC2 instances: {', '.join(extra_instances)}")
            ec2.terminate_instances(InstanceIds=extra_instances)
            ec2.get_waiter("instance_terminated").wait(
                InstanceIds=extra_instances,
                WaiterConfig={"Delay": 10, "MaxAttempts": 45},
            )
        else:
            lines.append("No extra learner-created EC2 instances found.")

    # Empty and delete learner-created S3 buckets. Terraform handles managed buckets.
    managed_buckets = set(s3_map.values())
    deleted_buckets = []
    try:
        for b in s3.list_buckets().get("Buckets", []):
            bname = b["Name"]
            if bname in managed_buckets:
                continue
            should_delete = bool(name_prefix and any(
                bname.startswith(f"{name_prefix}-{lid}-") for lid in learner_ids
            ))
            if not should_delete:
                try:
                    tag_resp = s3.get_bucket_tagging(Bucket=bname)
                    should_delete = belongs_to_lab(tag_resp.get("TagSet", []), bname)
                except ClientError:
                    should_delete = False
            if not should_delete:
                continue
            paginator = s3.get_paginator("list_object_versions")
            for page in paginator.paginate(Bucket=bname):
                objs = [
                    {"Key": o["Key"], "VersionId": o["VersionId"]}
                    for o in page.get("Versions", []) + page.get("DeleteMarkers", [])
                ]
                for i in range(0, len(objs), 1000):
                    s3.delete_objects(Bucket=bname, Delete={"Objects": objs[i:i + 1000]})
            s3.delete_bucket(Bucket=bname)
            deleted_buckets.append(bname)
        if deleted_buckets:
            lines.append(f"Deleted learner-created S3 buckets: {', '.join(deleted_buckets)}")
        else:
            lines.append("No learner-created S3 buckets found.")
    except ClientError as e:
        lines.append(f"S3 cleanup warning: {e}")

    # Delete extra security groups in all lab VPCs.
    for vpc_id in sorted(vpcs_to_scan):
        try:
            sg_resp = ec2.describe_security_groups(Filters=[{"Name": "vpc-id", "Values": [vpc_id]}])
            for sg in sg_resp.get("SecurityGroups", []):
                sg_id = sg.get("GroupId")
                if sg.get("GroupName") == "default" or sg_id in managed_sgs:
                    continue
                try:
                    ec2.delete_security_group(GroupId=sg_id)
                    lines.append(f"Deleted learner-created security group: {sg_id}")
                except ClientError as e:
                    lines.append(f"Security group cleanup warning for {sg_id}: {e}")
        except ClientError as e:
            lines.append(f"Security group lookup warning for {vpc_id}: {e}")

    # Fully remove learner-created VPCs. Leave Terraform-managed VPCs to Terraform.
    unmanaged_vpcs = sorted(vpcs_to_scan - managed_vpcs)
    for vpc_id in unmanaged_vpcs:
        try:
            for igw in ec2.describe_internet_gateways(
                Filters=[{"Name": "attachment.vpc-id", "Values": [vpc_id]}]
            ).get("InternetGateways", []):
                igw_id = igw["InternetGatewayId"]
                try:
                    ec2.detach_internet_gateway(InternetGatewayId=igw_id, VpcId=vpc_id)
                except ClientError:
                    pass
                ec2.delete_internet_gateway(InternetGatewayId=igw_id)
                lines.append(f"Deleted learner-created internet gateway: {igw_id}")

            for rt in ec2.describe_route_tables(Filters=[{"Name": "vpc-id", "Values": [vpc_id]}]).get("RouteTables", []):
                if any(a.get("Main") for a in rt.get("Associations", [])):
                    continue
                for assoc in rt.get("Associations", []):
                    assoc_id = assoc.get("RouteTableAssociationId")
                    if assoc_id and not assoc.get("Main"):
                        try:
                            ec2.disassociate_route_table(AssociationId=assoc_id)
                        except ClientError:
                            pass
                ec2.delete_route_table(RouteTableId=rt["RouteTableId"])
                lines.append(f"Deleted learner-created route table: {rt['RouteTableId']}")

            for subnet in ec2.describe_subnets(Filters=[{"Name": "vpc-id", "Values": [vpc_id]}]).get("Subnets", []):
                subnet_id = subnet["SubnetId"]
                if subnet_id not in managed_subnets:
                    ec2.delete_subnet(SubnetId=subnet_id)
                    lines.append(f"Deleted learner-created subnet: {subnet_id}")

            ec2.delete_vpc(VpcId=vpc_id)
            lines.append(f"Deleted learner-created VPC: {vpc_id}")
        except ClientError as e:
            lines.append(f"VPC cleanup warning for {vpc_id}: {e}")

    lines.append("Pre-destroy learner cleanup finished.")
    return "\n".join(lines) + "\n"

async def _run_tf_bg(job_id: str, cmd: list[str]):
    """Run terraform command in background and update jobs dict."""
    jobs[job_id]["status"] = "running"
    jobs[job_id]["started_at"] = _now()
    try:
        loop = asyncio.get_event_loop()
        rc, out, err = await loop.run_in_executor(
            None, lambda: _run_tf(cmd, timeout=3600)
        )
        jobs[job_id].update({
            "status":       "success" if rc == 0 else "failed",
            "returncode":   rc,
            "stdout":       out[-30000:],
            "stderr":       err[-5000:],
            "completed_at": _now(),
        })
        log.info("Job %s finished rc=%d", job_id, rc)
    except Exception as e:
        jobs[job_id].update({
            "status": "error", "error": str(e), "completed_at": _now()
        })
        log.error("Job %s error: %s", job_id, e)

async def _destroy_bg(job_id: str):
    jobs[job_id]["status"] = "running"
    jobs[job_id]["started_at"] = _now()
    try:
        loop = asyncio.get_event_loop()
        cleanup_log = await loop.run_in_executor(None, _cleanup_lab_vpc_extras)
        rc, out, err = await loop.run_in_executor(
            None, lambda: _run_tf(["terraform", "destroy", "-auto-approve", "-no-color"], timeout=3600)
        )
        jobs[job_id].update({
            "status":       "success" if rc == 0 else "failed",
            "returncode":   rc,
            "stdout":       (cleanup_log + out)[-30000:],
            "stderr":       err[-5000:],
            "completed_at": _now(),
        })
        log.info("Destroy job %s finished rc=%d", job_id, rc)
    except Exception as e:
        jobs[job_id].update({
            "status": "error", "error": str(e), "completed_at": _now()
        })
        log.error("Destroy job %s error: %s", job_id, e)

# ── Auth endpoints ────────────────────────────────────────────────────────────

@app.post("/auth/login")
def login(req: LoginReq):
    if ADMINS.get(req.username) != req.password:
        raise HTTPException(401, "Invalid credentials")
    tok = secrets.token_urlsafe(32)
    sessions[tok] = {"username": req.username, "issued_at": _now()}
    log.info("Login OK: %s", req.username)
    return {"token": tok, "username": req.username}

@app.post("/auth/logout")
def logout(req: Request):
    tok = _bearer(req)
    if tok:
        sessions.pop(tok, None)
    return {"ok": True}

@app.get("/auth/me")
def me(req: Request):
    u = _require_auth(req)
    return {"username": u, "role": "admin"}

# ── Health ────────────────────────────────────────────────────────────────────

@app.get("/health")
def health():
    return {
        "status": "ok",
        "terraform_dir": str(TERRAFORM_DIR),
        "terraform_dir_exists": TERRAFORM_DIR.exists(),
        "aws_region": AWS_REGION,
        "ts": _now(),
    }

# ── Labs ──────────────────────────────────────────────────────────────────────

@app.post("/labs/create")
async def create_labs(req: LabCreateReq, request: Request, bg: BackgroundTasks):
    _require_auth(request)

    if _TF_LOCK.locked():
        raise HTTPException(409, "Another Terraform operation is already running. Please wait.")

    if not TERRAFORM_DIR.exists():
        raise HTTPException(500, f"Terraform directory not found: {TERRAFORM_DIR}")

    # Terraform init (synchronous, fast)
    rc, _, err = _run_tf(["terraform", "init", "-no-color", "-upgrade"])
    if rc != 0:
        raise HTTPException(500, f"terraform init failed:\n{err[:3000]}")

    # Build vars list
    now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    tf_vars = [
        f"-var=learner_count={req.learner_count}",
        f"-var=lab_ttl_hours={req.lab_ttl_hours}",
        f"-var=admin_cidr={req.admin_cidr}",
        f"-var=lab_access_cidr={req.lab_access_cidr}",
        f"-var=budget_email={req.budget_email}",
        f"-var=budget_limit_usd={req.budget_limit_usd}",
        f"-var=enable_password_login={'true' if req.enable_password_login else 'false'}",
        f"-var=default_instance_type={req.instance_type}",
        f"-var=lab_start_time={now_iso}",
    ]

    # FIX: Write ssh_public_key to a tfvars JSON file to avoid shell escaping
    # and the "InvalidKey.Format" error from passing an empty string as a var.
    tfvars_file = TERRAFORM_DIR / "auto-generated.tfvars.json"
    if req.ssh_public_key.strip():
        tfvars_file.write_text(json.dumps({"ssh_public_key": req.ssh_public_key.strip()}))
        tf_vars.append(f"-var-file={tfvars_file}")
    else:
        # No key → remove any stale file so Terraform uses the default ""
        if tfvars_file.exists():
            tfvars_file.unlink()

    cmd = ["terraform", "apply", "-auto-approve", "-no-color"] + tf_vars

    jid = _job_id("create")
    jobs[jid] = {
        "type": "create",
        "status": "queued",
        "learner_count": req.learner_count,
        "instance_type": req.instance_type,
        "ttl_hours": req.lab_ttl_hours,
        "created_at": _now(),
    }

    async def _locked():
        async with _TF_LOCK:
            await _run_tf_bg(jid, cmd)
            # Cleanup temp file after apply
            if tfvars_file.exists():
                tfvars_file.unlink()

    bg.add_task(_locked)
    return {
        "job_id": jid,
        "message": f"Creating lab for {req.learner_count} learners. Poll /jobs/{jid}",
        "learner_count": req.learner_count,
    }


@app.post("/labs/destroy")
async def destroy_labs(req: LabDestroyReq, request: Request, bg: BackgroundTasks):
    _require_auth(request)
    if not req.confirm:
        raise HTTPException(400, "Set confirm=true to proceed")
    if _TF_LOCK.locked():
        raise HTTPException(409, "Another Terraform operation is running")

    jid = _job_id("destroy")
    jobs[jid] = {"type": "destroy", "status": "queued", "created_at": _now()}

    async def _locked():
        async with _TF_LOCK:
            await _destroy_bg(jid)

    bg.add_task(_locked)
    return {"job_id": jid, "message": "Destruction started. Poll /jobs/{job_id}"}


@app.get("/labs/status")
def labs_status(req: Request):
    _require_auth(req)
    outputs = _tf_all_outputs()
    if not outputs:
        return {"status": "not_provisioned", "learner_count": 0}

    def val(k):
        return (outputs.get(k) or {}).get("value")

    return {
        "status": "active",
        "learner_count":    val("learner_count") or 0,
        "expire_at":        val("lab_expire_at") or "",
        "learner_ec2_ips":  val("learner_ec2_ips") or {},
        "learner_usernames": val("learner_usernames") or {},
        "learner_s3_buckets": val("learner_s3_buckets") or {},
        "learner_vpc_ids":  val("learner_vpc_ids") or {},
        "learner_instance_ids": val("learner_instance_ids") or {},
        "last_checked": _now(),
    }


@app.get("/labs/outputs")
def labs_outputs(req: Request):
    _require_auth(req)
    outputs = _tf_all_outputs()
    return {k: v.get("value") for k, v in outputs.items() if not v.get("sensitive", False)}


@app.post("/labs/ec2/action")
def ec2_action(req: EC2ActionReq, request: Request):
    _require_auth(request)
    if req.action not in ("start", "stop", "reboot"):
        raise HTTPException(400, "action must be: start | stop | reboot")

    outputs = _tf_all_outputs()
    inst_map = (outputs.get("learner_instance_ids") or {}).get("value", {})
    if not inst_map:
        raise HTTPException(404, "No instances found in Terraform state")

    targets = req.learner_ids or list(inst_map.keys())
    ids = [v for k, v in inst_map.items() if k in targets and v and v != "pending"]
    if not ids:
        raise HTTPException(400, "No valid instances found for given learner IDs")

    method_map = {"start": "start_instances", "stop": "stop_instances", "reboot": "reboot_instances"}
    try:
        ec2 = boto3.client("ec2", region_name=AWS_REGION)
        getattr(ec2, method_map[req.action])(InstanceIds=ids)
        return {"ok": True, "action": req.action, "instances": ids, "count": len(ids)}
    except (ClientError, NoCredentialsError) as e:
        raise HTTPException(500, str(e))


# ── Learners ──────────────────────────────────────────────────────────────────

@app.get("/learners/credentials")
def credentials(req: Request):
    _require_auth(req)
    outputs = _tf_all_outputs()
    if not outputs:
        raise HTTPException(404, "No labs provisioned yet. Run terraform apply first.")

    summary = _tf_output("learner_summary") or {}
    priv    = _tf_output("learner_private_keys") or {}
    export  = _tf_output("learner_credentials_export") or ""

    return {
        "count":       len(summary),
        "learners":    summary,
        "private_keys": priv,
        "export_text": export,
    }


# ── Monitoring ────────────────────────────────────────────────────────────────

@app.get("/monitoring/summary")
def monitoring(req: Request):
    _require_auth(req)
    outputs = _tf_all_outputs()

    def val(k):
        return (outputs.get(k) or {}).get("value")

    ips    = val("learner_ec2_ips") or {}
    active = [j for j, d in jobs.items() if d.get("status") in ("queued", "running")]

    return {
        "status":       "active" if ips else "not_provisioned",
        "account_id":   val("aws_account_id") or "unknown",
        "region":       val("aws_region") or AWS_REGION,
        "learner_count": val("learner_count") or 0,
        "expire_at":    val("lab_expire_at") or "",
        "learner_ec2_ips": ips,
        "active_jobs":  active,
        "total_jobs":   len(jobs),
        "last_checked": _now(),
    }


@app.get("/monitoring/budgets")
def budgets(req: Request):
    _require_auth(req)
    try:
        sts     = boto3.client("sts")
        account = sts.get_caller_identity()["Account"]
        client  = boto3.client("budgets", region_name="us-east-1")
        resp    = client.describe_budgets(AccountId=account)
        result  = []
        for b in resp.get("Budgets", []):
            cs = b.get("CalculatedSpend", {})
            result.append({
                "name":       b["BudgetName"],
                "limit_usd":  b["BudgetLimit"]["Amount"],
                "actual":     cs.get("ActualSpend", {}).get("Amount", "N/A"),
                "forecasted": cs.get("ForecastedSpend", {}).get("Amount", "N/A"),
                "time_unit":  b["TimeUnit"],
            })
        return {
            "budgets": result,
            "warning": "AWS Budgets data is delayed up to 8 hours — not a real-time limit.",
        }
    except Exception as e:
        return {"budgets": [], "error": str(e)}


# ── Jobs ──────────────────────────────────────────────────────────────────────

@app.get("/jobs")
def list_jobs(req: Request):
    _require_auth(req)
    return {"count": len(jobs), "jobs": jobs}

@app.get("/jobs/{jid}")
def get_job(jid: str, req: Request):
    _require_auth(req)
    if jid not in jobs:
        raise HTTPException(404, "Job not found")
    return jobs[jid]


# ── UI ────────────────────────────────────────────────────────────────────────

UI_FILE = BASE_DIR / "ui" / "index.html"

@app.get("/", response_class=HTMLResponse)
@app.get("/ui", response_class=HTMLResponse)
def ui():
    if UI_FILE.exists():
        return HTMLResponse(UI_FILE.read_text(encoding="utf-8"))
    return HTMLResponse("""
    <html><body style="background:#111;color:#eee;font-family:sans-serif;padding:40px">
    <h2>Cloud Lab Control Plane</h2>
    <p>UI file not found at <code>ui/index.html</code></p>
    <p>API docs: <a href="/docs" style="color:#4f8ef7">/docs</a></p>
    </body></html>""")
