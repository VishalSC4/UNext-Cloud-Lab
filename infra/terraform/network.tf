# One fully isolated network stack per learner:
# VPC /16 → Subnet /24 → IGW → Route Table → Security Group

resource "aws_vpc" "learner" {
  for_each             = local.learner_set
  cidr_block           = local.learner_vpc_cidr[each.key]
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-vpc"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_internet_gateway" "learner" {
  for_each = local.learner_set
  vpc_id   = aws_vpc.learner[each.key].id
  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-igw"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_subnet" "learner" {
  for_each                = local.learner_set
  vpc_id                  = aws_vpc.learner[each.key].id
  cidr_block              = local.learner_subnet_cidr[each.key]
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-subnet"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_route_table" "learner" {
  for_each = local.learner_set
  vpc_id   = aws_vpc.learner[each.key].id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.learner[each.key].id
  }
  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-rt"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle { ignore_changes = [tags["ExpireAt"]] }
}

resource "aws_route_table_association" "learner" {
  for_each       = local.learner_set
  subnet_id      = aws_subnet.learner[each.key].id
  route_table_id = aws_route_table.learner[each.key].id
}

resource "aws_security_group" "learner" {
  for_each    = local.learner_set
  name        = "${local.name_prefix}-${each.key}-sg"
  description = "Lab SG for ${each.key}"
  vpc_id      = aws_vpc.learner[each.key].id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.admin_cidr]
  }
  ingress {
    description = "Lab web app"
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = [var.lab_access_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name      = "${local.name_prefix}-${each.key}-sg"
    LearnerId = each.key
    ExpireAt  = local.expire_at
  })
  lifecycle {
    create_before_destroy = true
    ignore_changes        = [tags["ExpireAt"]]
  }
}
