locals {
  # Learner IDs: learner-01 … learner-N  (fully dynamic)
  learner_ids = [for i in range(1, var.learner_count + 1) : format("learner-%02d", i)]
  learner_set = toset(local.learner_ids)

  # 0-based index per learner for CIDR generation
  learner_index = { for idx, id in local.learner_ids : id => idx }

  # Per-learner VPC /16:     10.1.0.0/16 … 10.50.0.0/16
  learner_vpc_cidr = { for id, idx in local.learner_index : id => "10.${idx + 1}.0.0/16" }

  # Per-learner subnet /24:  10.1.1.0/24 … 10.50.1.0/24
  learner_subnet_cidr = { for id, idx in local.learner_index : id => "10.${idx + 1}.1.0/24" }

  # Stable ExpireAt — control plane sets lab_start_time once so tag doesn't drift
  _start    = var.lab_start_time != "" ? var.lab_start_time : timestamp()
  expire_at = formatdate("YYYY-MM-DD'T'hh:mm:ss'Z'", timeadd(local._start, "${var.lab_ttl_hours}h"))

  name_prefix         = "${var.project_name}-${var.environment}"
  cleanup_lambda_name = "${local.name_prefix}-cleanup"
  cleanup_rule_name   = "${local.name_prefix}-ttl-cleanup"
  sns_topic_name      = "${local.name_prefix}-budget-alerts"
  resolved_ami_id     = var.ami_id != "" ? var.ami_id : data.aws_ami.ubuntu.id

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
    AutoDelete  = "true"
  }
}
