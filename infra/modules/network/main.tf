# Private subnets plus a NAT *instance* (much cheaper than a NAT Gateway, and it can be stopped).
# The private subnets have no internet route of their own: 0.0.0.0/0 goes to the NAT EC2.

# Latest Amazon Linux 2023 AMI for the NAT's CPU architecture. Only used when the NAT is
# (re)created; lifecycle.ignore_changes keeps a newer AMI from replacing a running instance.
data "aws_ssm_parameter" "nat_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${var.nat_architecture}"
}

resource "aws_subnet" "private" {
  for_each = var.private_subnets

  vpc_id                  = var.vpc_id
  availability_zone       = each.value.availability_zone
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = false # private: never hand out public IPs
  tags                    = { Name = "${var.name}-private-${each.key}" }
}

# Routes are separate aws_route resources, so no inline route list here
resource "aws_route_table" "private" {
  vpc_id = var.vpc_id
  tags   = { Name = "${var.name}-private-rt" }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# ---------- NAT instance ----------
resource "aws_iam_role" "nat" {
  name        = "${var.name}-nat"
  description = "Allows EC2 instances to call AWS services on your behalf."
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Session Manager only (no SSH)
resource "aws_iam_role_policy_attachment" "nat_ssm" {
  role       = aws_iam_role.nat.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "nat" {
  name = "${var.name}-nat"
  role = aws_iam_role.nat.name
}

resource "aws_instance" "nat" {
  ami                    = data.aws_ssm_parameter.nat_ami.insecure_value
  instance_type          = var.nat_instance_type
  subnet_id              = var.public_subnet_id
  vpc_security_group_ids = [var.nat_security_group_id]
  iam_instance_profile   = aws_iam_instance_profile.nat.name
  source_dest_check      = false # required: it forwards traffic that isn't addressed to itself
  user_data              = file("${path.module}/files/nat-user-data.sh")

  credit_specification {
    cpu_credits = "standard" # no surprise charges for burst CPU
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size = 8
    volume_type = "gp3"
  }

  # Project + Role let Ansible's dynamic inventory find this instance (group role_nat)
  tags = {
    Name    = "${var.name}-nat"
    Project = var.name
    Role    = "nat"
  }

  lifecycle {
    # A new AMI or an edited script must never replace a running instance
    ignore_changes = [ami, user_data, user_data_replace_on_change]
  }
}

resource "aws_route" "private_default" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nat.primary_network_interface_id
}
