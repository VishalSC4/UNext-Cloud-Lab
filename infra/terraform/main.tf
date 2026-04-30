# ─────────────────────────────────────────────────────────────────────────────
# DATA SOURCES
# ─────────────────────────────────────────────────────────────────────────────

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" { state = "available" }

# ─────────────────────────────────────────────────────────────────────────────
# RANDOM
# ─────────────────────────────────────────────────────────────────────────────

resource "random_id" "bucket_suffix" {
  for_each    = local.learner_set
  byte_length = 4
}

resource "random_password" "student_os_password" {
  for_each    = var.enable_password_login ? local.learner_set : toset([])
  length      = 14
  special     = false
  min_lower   = 3
  min_upper   = 3
  min_numeric = 3
}

# ─────────────────────────────────────────────────────────────────────────────
# SSH KEY PAIRS
#
# FIX: Root cause of "Key is not in valid OpenSSH public key format":
#   - Old code: aws_key_pair with count=0 when key is empty → EC2 has no key
#   - Old code: passing raw variable directly → whitespace/CRLF broke import
#
# Solution:
#   - When admin provides a key:   one shared key pair using trimspace()
#   - When no key provided:        auto-generate RSA key per learner via tls provider
#   - EC2 instance ALWAYS has a key pair → SSH always works
# ─────────────────────────────────────────────────────────────────────────────

# Auto-generate one RSA key per learner (only when no key provided)
resource "tls_private_key" "learner" {
  for_each  = var.ssh_public_key == "" ? local.learner_set : toset([])
  algorithm = "RSA"
  rsa_bits  = 4096
}

# Shared key pair when admin provides their own public key
resource "aws_key_pair" "shared" {
  count      = var.ssh_public_key != "" ? 1 : 0
  key_name   = "${local.name_prefix}-shared-keypair"
  public_key = trimspace(var.ssh_public_key) # trimspace() eliminates CRLF/whitespace

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-shared-keypair" })
}

# Per-learner auto-generated key pair
resource "aws_key_pair" "learner" {
  for_each   = var.ssh_public_key == "" ? local.learner_set : toset([])
  key_name   = "${local.name_prefix}-${each.key}-keypair"
  public_key = tls_private_key.learner[each.key].public_key_openssh

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-keypair"
    LearnerId = each.key
  })
}

# ─────────────────────────────────────────────────────────────────────────────
# S3 BUCKETS — one per learner
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_s3_bucket" "learner" {
  for_each      = local.learner_set
  bucket        = "${local.name_prefix}-${each.key}-${random_id.bucket_suffix[each.key].hex}"
  force_destroy = true

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-bucket"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_s3_bucket_public_access_block" "learner" {
  for_each                = local.learner_set
  bucket                  = aws_s3_bucket.learner[each.key].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "learner" {
  for_each = local.learner_set
  bucket   = aws_s3_bucket.learner[each.key].id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

# ─────────────────────────────────────────────────────────────────────────────
# IAM ROLE for Lambda cleanup
# ─────────────────────────────────────────────────────────────────────────────

resource "aws_iam_role" "cleanup_lambda" {
  name = "${local.name_prefix}-cleanup-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = merge(local.common_tags, { Name = "${local.name_prefix}-cleanup-role" })
}

resource "aws_iam_role_policy" "cleanup_lambda" {
  name = "${local.name_prefix}-cleanup-policy"
  role = aws_iam_role.cleanup_lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EC2"
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances", "ec2:DescribeTags", "ec2:DescribeInstanceStatus",
          "ec2:TerminateInstances", "ec2:StopInstances",
          "ec2:DescribeVpcs", "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups",
          "ec2:DescribeRouteTables", "ec2:DescribeInternetGateways",
          "ec2:DeleteSecurityGroup", "ec2:DeleteSubnet", "ec2:DeleteRouteTable",
          "ec2:DetachInternetGateway", "ec2:DeleteInternetGateway", "ec2:DeleteVpc",
          "ec2:DescribeKeyPairs", "ec2:DeleteKeyPair",
        ]
        Resource = "*"
      },
      {
        Sid    = "IAM"
        Effect = "Allow"
        Action = [
          "iam:ListUsers", "iam:GetUser", "iam:DeleteUser",
          "iam:ListAccessKeys", "iam:DeleteAccessKey",
          "iam:ListUserPolicies", "iam:DeleteUserPolicy",
          "iam:ListAttachedUserPolicies", "iam:DetachUserPolicy",
          "iam:DeletePolicy", "iam:ListGroupsForUser", "iam:RemoveUserFromGroup",
          "iam:DeleteLoginProfile",
        ]
        Resource = "*"
      },
      {
        Sid    = "S3"
        Effect = "Allow"
        Action = [
          "s3:ListAllMyBuckets", "s3:ListBucket", "s3:GetBucketTagging",
          "s3:DeleteObject", "s3:DeleteObjectVersion",
          "s3:ListBucketVersions", "s3:DeleteBucket",
        ]
        Resource = "*"
      },
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "cleanup_basic" {
  role       = aws_iam_role.cleanup_lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}
