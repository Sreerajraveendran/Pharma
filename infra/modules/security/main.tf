# Who may talk to whom:
#   CloudFront --80--> ALB --80--> app EC2 --5432--> RDS
#                                  app EC2 --all--> NAT EC2 --> internet
# Each rule is its own resource (not inline ingress/egress blocks), so changing one rule never touches the others.
# NOTE: security group name and description force replacement when changed.

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "ALB - HTTP from CloudFront only"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "ec2" {
  name        = "${var.name}-ec2"
  description = "PharmaCore API - CloudFront only"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "nat" {
  name        = "${var.name}-nat"
  description = "NAT instance - traffic from app EC2 only"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "rds" {
  name        = "${var.name}-rds"
  description = "PharmaCore DB - from API only"
  vpc_id      = var.vpc_id
}

# --- ALB: only CloudFront may reach it ---
resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
}

resource "aws_vpc_security_group_egress_rule" "alb_all" {
  security_group_id = aws_security_group.alb.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- App EC2: only the ALB may reach nginx ---
resource "aws_vpc_security_group_ingress_rule" "ec2_from_alb" {
  security_group_id            = aws_security_group.ec2.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "ec2_all" {
  security_group_id = aws_security_group.ec2.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- NAT EC2: forwards traffic for the app EC2 only ---
resource "aws_vpc_security_group_ingress_rule" "nat_from_ec2" {
  security_group_id            = aws_security_group.nat.id
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.ec2.id
}

resource "aws_vpc_security_group_egress_rule" "nat_all" {
  security_group_id = aws_security_group.nat.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- RDS: PostgreSQL from the app EC2 only ---
resource "aws_vpc_security_group_ingress_rule" "rds_from_ec2" {
  security_group_id            = aws_security_group.rds.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.ec2.id
}

resource "aws_vpc_security_group_egress_rule" "rds_all" {
  security_group_id = aws_security_group.rds.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
