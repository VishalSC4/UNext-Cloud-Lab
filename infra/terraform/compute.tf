resource "aws_instance" "learner" {
  for_each = local.learner_set

  ami                         = local.resolved_ami_id
  instance_type               = var.default_instance_type
  subnet_id                   = aws_subnet.learner[each.key].id
  vpc_security_group_ids      = [aws_security_group.learner[each.key].id]
  associate_public_ip_address = true

  # FIX: always assign a key pair.
  # Shared key when admin provided one, otherwise per-learner auto-generated key.
  key_name = var.ssh_public_key != "" ? aws_key_pair.shared[0].key_name : aws_key_pair.learner[each.key].key_name

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    delete_on_termination = true
    encrypted             = true
    tags = merge(local.common_tags, {
      Name      = "${local.name_prefix}-${each.key}-vol"
      LearnerId = each.key
    })
  }

  user_data = base64encode(templatefile("${path.module}/templates/user_data.sh.tftpl", {
    learner_id            = each.key
    project_name          = var.project_name
    environment           = var.environment
    enable_password_login = var.enable_password_login
    student_password      = var.enable_password_login ? random_password.student_os_password[each.key].result : "disabled"
    expire_at             = local.expire_at
    aws_region            = var.aws_region
    iam_access_key_id     = aws_iam_access_key.learner[each.key].id
    iam_secret_key        = aws_iam_access_key.learner[each.key].secret
    s3_bucket_name        = aws_s3_bucket.learner[each.key].bucket
  }))

  tags = merge(local.common_tags, {
    Name       = "${local.name_prefix}-${each.key}"
    LearnerId  = each.key
    ExpireAt   = local.expire_at
    AutoDelete = "true"
  })

  lifecycle {
    ignore_changes = [ami, user_data, tags["ExpireAt"]]
  }

  depends_on = [
    aws_internet_gateway.learner,
    aws_route_table_association.learner,
    aws_iam_access_key.learner,
  ]
}
