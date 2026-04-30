# IAM - per-learner accounts, credentials, and scoped lab permissions.

resource "aws_iam_user" "learner" {
  for_each      = local.learner_set
  name          = "${local.name_prefix}-${each.key}"
  force_destroy = true
  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_iam_user_login_profile" "learner" {
  for_each                = local.learner_set
  user                    = aws_iam_user.learner[each.key].name
  password_length         = 16
  password_reset_required = false
  lifecycle { ignore_changes = [password_reset_required] }
}

resource "aws_iam_access_key" "learner" {
  for_each = local.learner_set
  user     = aws_iam_user.learner[each.key].name
}

resource "aws_iam_policy" "learner_guardrails" {
  for_each    = local.learner_set
  name        = "${local.name_prefix}-${each.key}-guardrails"
  description = "Deny expensive, dangerous, wrong-region, and cross-learner actions."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "DenyDangerousAndExpensive"
        Effect = "Deny"
        Action = [
          "iam:CreateUser", "iam:CreateRole", "iam:CreatePolicy", "iam:CreateGroup",
          "iam:Delete*", "iam:Attach*", "iam:Detach*",
          "iam:Put*", "iam:Add*", "iam:Remove*", "iam:PassRole",
          "aws-portal:*", "billing:*", "budgets:ModifyBudget",
          "budgets:DeleteBudget", "ce:*", "account:*", "organizations:*",
          "ec2:CreateNatGateway", "ec2:AllocateAddress",
          "eks:*", "sagemaker:*", "bedrock:*",
          "cloudtrail:Delete*", "cloudtrail:StopLogging", "cloudtrail:UpdateTrail",
        ]
        Resource = "*"
      },
      {
        Sid      = "DenyLargeEC2"
        Effect   = "Deny"
        Action   = "ec2:RunInstances"
        Resource = "arn:aws:ec2:*:*:instance/*"
        Condition = {
          StringNotEqualsIfExists = { "ec2:InstanceType" = var.allowed_instance_types }
        }
      },
      {
        Sid      = "DenyLargeRDS"
        Effect   = "Deny"
        Action   = "rds:CreateDBInstance"
        Resource = "*"
        Condition = {
          StringNotEqualsIfExists = {
            "rds:DatabaseClass" = [
              "db.t3.micro", "db.t3.small",
              "db.t4g.micro", "db.t4g.small",
              "db.t2.micro", "db.t2.small",
            ]
          }
        }
      },
      {
        Sid    = "DenyOtherLearnerEC2"
        Effect = "Deny"
        Action = [
          "ec2:StartInstances", "ec2:StopInstances", "ec2:RebootInstances",
          "ec2:TerminateInstances", "ec2:ModifyInstanceAttribute",
          "ec2:AuthorizeSecurityGroup*", "ec2:RevokeSecurityGroup*",
          "ec2:DeleteSecurityGroup", "ec2:DeleteVpc", "ec2:ModifyVpcAttribute",
          "ec2:DeleteSubnet", "ec2:ModifySubnetAttribute", "ec2:DeleteRouteTable",
          "ec2:DeleteInternetGateway", "ec2:DetachInternetGateway",
        ]
        Resource = "arn:aws:ec2:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*/*"
        Condition = {
          StringNotEquals = { "aws:ResourceTag/LearnerId" = each.key }
        }
      },
      {
        Sid    = "DenyOtherLearnerRDS"
        Effect = "Deny"
        Action = [
          "rds:DeleteDBInstance", "rds:ModifyDBInstance",
          "rds:StartDBInstance", "rds:StopDBInstance", "rds:RebootDBInstance",
        ]
        Resource = "arn:aws:rds:${var.aws_region}:${data.aws_caller_identity.current.account_id}:db:*"
        Condition = {
          StringNotEquals = { "aws:ResourceTag/LearnerId" = each.key }
        }
      },
      {
        Sid      = "DenyWrongRegion"
        Effect   = "Deny"
        Action   = ["ec2:*", "rds:*", "s3:CreateBucket"]
        Resource = "*"
        Condition = {
          StringNotEquals = { "aws:RequestedRegion" = var.aws_region }
        }
      },
      {
        Sid      = "AllowAWSServiceLinkedRoles"
        Effect   = "Allow"
        Action   = "iam:CreateServiceLinkedRole"
        Resource = "*"
        Condition = {
          StringEquals = {
            "iam:AWSServiceName" = [
              "rds.amazonaws.com",
              "ec2.amazonaws.com",
            ]
          }
        }
      },
    ]
  })

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-guardrails"
    LearnerId = each.key
  })
}

resource "aws_iam_policy" "learner_ec2" {
  for_each    = local.learner_set
  name        = "${local.name_prefix}-${each.key}-ec2"
  description = "Learner EC2, VPC, subnet, route, key pair, and security group access."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowLabEC2"
        Effect = "Allow"
        Action = [
          "ec2:Describe*", "ec2:Get*", "ec2:List*", "ec2:RunInstances",
          "ec2:CreateTags", "ec2:CreateVpc", "ec2:DeleteVpc",
          "ec2:ModifyVpcAttribute", "ec2:CreateSubnet", "ec2:DeleteSubnet",
          "ec2:ModifySubnetAttribute", "ec2:CreateRouteTable",
          "ec2:DeleteRouteTable", "ec2:AssociateRouteTable",
          "ec2:DisassociateRouteTable", "ec2:CreateRoute", "ec2:ReplaceRoute",
          "ec2:DeleteRoute", "ec2:CreateSecurityGroup", "ec2:DeleteSecurityGroup",
          "ec2:AuthorizeSecurityGroup*", "ec2:RevokeSecurityGroup*",
          "ec2:CreateInternetGateway", "ec2:DeleteInternetGateway",
          "ec2:AttachInternetGateway", "ec2:DetachInternetGateway",
          "ec2:CreateKeyPair", "ec2:ImportKeyPair", "ec2:DeleteKeyPair",
          "ec2:StartInstances", "ec2:StopInstances", "ec2:RebootInstances",
          "ec2:TerminateInstances", "ec2:ModifyInstanceAttribute",
        ]
        Resource = "*"
      },
      {
        Sid      = "AllowInstanceConnect"
        Effect   = "Allow"
        Action   = "ec2-instance-connect:SendSSHPublicKey"
        Resource = "*"
        Condition = {
          StringEquals = {
            "ec2:osuser" = ["ubuntu", "ec2-user"]
          }
        }
      },
      {
        Sid      = "AllowInstanceConnectEndpointTunnel"
        Effect   = "Allow"
        Action   = "ec2-instance-connect:OpenTunnel"
        Resource = "*"
      },
    ]
  })

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-ec2"
    LearnerId = each.key
  })
}

resource "aws_iam_policy" "learner_s3" {
  for_each    = local.learner_set
  name        = "${local.name_prefix}-${each.key}-s3"
  description = "Learner S3 access for the managed bucket and learner-named buckets."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowLabS3"
      Effect = "Allow"
      Action = [
        "s3:CreateBucket", "s3:DeleteBucket",
        "s3:GetBucket*", "s3:ListBucket", "s3:PutBucketTagging",
        "s3:PutBucketVersioning", "s3:PutBucketEncryption",
        "s3:PutBucketPublicAccessBlock", "s3:GetObject", "s3:PutObject",
        "s3:DeleteObject", "s3:DeleteObjectVersion",
      ]
      Resource = [
        aws_s3_bucket.learner[each.key].arn,
        "${aws_s3_bucket.learner[each.key].arn}/*",
        "arn:aws:s3:::${local.name_prefix}-${each.key}-*",
        "arn:aws:s3:::${local.name_prefix}-${each.key}-*/*",
      ]
      },
      {
        Sid      = "AllowS3ConsoleList"
        Effect   = "Allow"
        Action   = "s3:ListAllMyBuckets"
        Resource = "*"
    }]
  })

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-s3"
    LearnerId = each.key
  })
}

resource "aws_iam_policy" "learner_rds_monitoring" {
  for_each    = local.learner_set
  name        = "${local.name_prefix}-${each.key}-rds-monitor"
  description = "Learner RDS, monitoring, and self-service read access."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowRDSMonitoringAndSelf"
      Effect = "Allow"
      Action = [
        "rds:CreateDBInstance", "rds:DeleteDBInstance",
        "rds:ModifyDBInstance", "rds:StartDBInstance",
        "rds:StopDBInstance", "rds:RebootDBInstance",
        "rds:CreateDBSubnetGroup", "rds:DeleteDBSubnetGroup",
        "rds:ModifyDBSubnetGroup", "rds:AddTagsToResource",
        "rds:ListTagsForResource", "rds:Describe*", "rds:List*",
        "cloudwatch:Get*", "cloudwatch:List*", "cloudwatch:Describe*",
        "logs:Describe*", "logs:Get*", "logs:FilterLogEvents",
        "iam:GetUser", "iam:ListAccessKeys", "iam:GetAccessKeyLastUsed",
        "iam:ChangePassword", "iam:GetLoginProfile",
        "iam:ListUserPolicies", "iam:ListAttachedUserPolicies",
        "sts:GetCallerIdentity", "budgets:ViewBudget", "budgets:DescribeBudgets",
      ]
      Resource = "*"
    }]
  })

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-rds-monitor"
    LearnerId = each.key
  })
}

resource "aws_iam_user_policy_attachment" "learner_guardrails" {
  for_each   = local.learner_set
  user       = aws_iam_user.learner[each.key].name
  policy_arn = aws_iam_policy.learner_guardrails[each.key].arn
}

resource "aws_iam_user_policy_attachment" "learner_ec2" {
  for_each   = local.learner_set
  user       = aws_iam_user.learner[each.key].name
  policy_arn = aws_iam_policy.learner_ec2[each.key].arn
}

resource "aws_iam_user_policy_attachment" "learner_s3" {
  for_each   = local.learner_set
  user       = aws_iam_user.learner[each.key].name
  policy_arn = aws_iam_policy.learner_s3[each.key].arn
}

resource "aws_iam_user_policy_attachment" "learner_rds_monitoring" {
  for_each   = local.learner_set
  user       = aws_iam_user.learner[each.key].name
  policy_arn = aws_iam_policy.learner_rds_monitoring[each.key].arn
}
