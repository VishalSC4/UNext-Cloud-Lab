output "aws_account_id" { value = data.aws_caller_identity.current.account_id }
output "aws_region" { value = var.aws_region }
output "ami_used" { value = local.resolved_ami_id }
output "learner_count" { value = var.learner_count }
output "lab_expire_at" { value = local.expire_at }
output "budget_sns_topic_arn" { value = aws_sns_topic.budget_alerts.arn }
output "cleanup_lambda_arn" { value = aws_lambda_function.cleanup.arn }

output "learner_ec2_ips" {
  description = "Public IPs per learner (non-sensitive)"
  value       = { for id in local.learner_ids : id => try(aws_instance.learner[id].public_ip, "pending") }
}

output "learner_instance_ids" {
  value = { for id in local.learner_ids : id => try(aws_instance.learner[id].id, "pending") }
}

output "learner_usernames" {
  value = { for id in local.learner_ids : id => aws_iam_user.learner[id].name }
}

output "learner_s3_buckets" {
  value = { for id in local.learner_ids : id => aws_s3_bucket.learner[id].bucket }
}

output "learner_vpc_ids" {
  value = { for id in local.learner_ids : id => aws_vpc.learner[id].id }
}

# Full sensitive details — retrieve with: terraform output -json learner_summary
output "learner_summary" {
  description = "Complete per-learner details including credentials (sensitive)"
  sensitive   = true
  value = {
    for id in local.learner_ids : id => {
      learner_id        = id
      username          = aws_iam_user.learner[id].name
      console_password  = aws_iam_user_login_profile.learner[id].password
      console_login_url = "https://${data.aws_caller_identity.current.account_id}.signin.aws.amazon.com/console"
      access_key_id     = aws_iam_access_key.learner[id].id
      secret_access_key = aws_iam_access_key.learner[id].secret
      ec2_public_ip     = try(aws_instance.learner[id].public_ip, "pending")
      ec2_instance_id   = try(aws_instance.learner[id].id, "pending")
      ec2_state         = try(aws_instance.learner[id].instance_state, "pending")
      ssh_command = var.ssh_public_key != "" ? (
        "ssh -i <your-key.pem> ubuntu@${try(aws_instance.learner[id].public_ip, "pending")}"
        ) : (
        "ssh -i ${id}.pem ubuntu@${try(aws_instance.learner[id].public_ip, "pending")}"
      )
      lab_web_url       = "http://${try(aws_instance.learner[id].public_ip, "pending")}:8000"
      s3_bucket         = aws_s3_bucket.learner[id].bucket
      vpc_id            = aws_vpc.learner[id].id
      subnet_id         = aws_subnet.learner[id].id
      security_group_id = aws_security_group.learner[id].id
      expire_at         = local.expire_at
      aws_configure_cmds = join("\n", [
        "aws configure set aws_access_key_id ${aws_iam_access_key.learner[id].id}",
        "aws configure set aws_secret_access_key ${aws_iam_access_key.learner[id].secret}",
        "aws configure set region ${var.aws_region}",
      ])
    }
  }
}

# Auto-generated private keys — only populated when ssh_public_key = ""
# Save with: terraform output -json learner_private_keys | jq -r '.["learner-01"]' > learner-01.pem
output "learner_private_keys" {
  description = "RSA private keys per learner (only when auto-generated)"
  sensitive   = true
  value = var.ssh_public_key == "" ? {
    for id in local.learner_ids : id => tls_private_key.learner[id].private_key_pem
  } : {}
}

# Human-readable credentials block
output "learner_credentials_export" {
  description = "Ready-to-paste credentials for all learners (sensitive)"
  sensitive   = true
  value = join("\n\n", [
    for id in local.learner_ids : join("\n", [
      "========================================",
      "LEARNER: ${upper(id)}",
      "========================================",
      "Console  : https://${data.aws_caller_identity.current.account_id}.signin.aws.amazon.com/console",
      "Username : ${aws_iam_user.learner[id].name}",
      "Password : ${aws_iam_user_login_profile.learner[id].password}",
      "Key ID   : ${aws_iam_access_key.learner[id].id}",
      "Secret   : ${aws_iam_access_key.learner[id].secret}",
      "EC2 IP   : ${try(aws_instance.learner[id].public_ip, "pending")}",
      "SSH      : ssh ubuntu@${try(aws_instance.learner[id].public_ip, "pending")}",
      "WebApp   : http://${try(aws_instance.learner[id].public_ip, "pending")}:8000",
      "S3       : ${aws_s3_bucket.learner[id].bucket}",
      "VPC      : ${aws_vpc.learner[id].id}",
      "Expires  : ${local.expire_at}",
      "----------------------------------------",
    ])
  ])
}
