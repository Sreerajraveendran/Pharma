# dev environment, on-demand layer: the ALB. Apply at the start of a study session (after the
# app EC2 is running), destroy at the end. It only READS what ../core created, by name or tag.

locals {
  name = "pharmacore"
}

data "aws_vpc" "default" {
  default = true
}

# Default (public) subnets in two AZs; an ALB needs at least two
data "aws_subnet" "public" {
  for_each          = toset(["${var.region}a", "${var.region}b"])
  vpc_id            = data.aws_vpc.default.id
  availability_zone = each.value
  default_for_az    = true
}

data "aws_security_group" "alb" {
  vpc_id = data.aws_vpc.default.id
  name   = "${local.name}-alb"
}

data "aws_instance" "app" {
  filter {
    name   = "tag:Name"
    values = ["${local.name}-api-private"]
  }
  filter {
    name   = "instance-state-name"
    values = ["pending", "running", "stopping", "stopped"]
  }
}

data "aws_ssm_parameter" "origin_verify" {
  name            = "/${local.name}/lab/ORIGIN_VERIFY"
  with_decryption = true
}

module "alb" {
  source = "../../../modules/alb"

  name                = local.name
  vpc_id              = data.aws_vpc.default.id
  public_subnet_ids   = [for s in data.aws_subnet.public : s.id]
  security_group_id   = data.aws_security_group.alb.id
  target_instance_id  = data.aws_instance.app.id
  origin_verify_value = data.aws_ssm_parameter.origin_verify.value
  deletion_protection = false
}
