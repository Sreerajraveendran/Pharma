# dev environment, permanent layer: everything except the on-demand ALB (see ../alb).
# The modules are shared; a prod environment would call the same modules with prod values.

locals {
  name       = "pharmacore"
  account_id = data.aws_caller_identity.current.account_id
}

# ---------- Lookups: the default VPC is read, never managed ----------
data "aws_caller_identity" "current" {}

data "aws_vpc" "default" {
  default = true
}

data "aws_subnet" "public_1b" {
  vpc_id            = data.aws_vpc.default.id
  availability_zone = "${var.region}b"
  default_for_az    = true
}

# ---------- Layers ----------
module "security" {
  source = "../../../modules/security"

  name   = local.name
  vpc_id = data.aws_vpc.default.id
}

module "network" {
  source = "../../../modules/network"

  name   = local.name
  vpc_id = data.aws_vpc.default.id
  private_subnets = {
    "1a" = { availability_zone = "${var.region}a", cidr = "172.31.64.0/20" }
    "1b" = { availability_zone = "${var.region}b", cidr = "172.31.48.0/20" }
  }
  public_subnet_id      = data.aws_subnet.public_1b.id
  nat_security_group_id = module.security.nat_security_group_id
  nat_instance_type     = "t4g.micro"
  nat_architecture      = "arm64"
}

module "app_server" {
  source = "../../../modules/app-server"

  name              = local.name
  region            = var.region
  account_id        = local.account_id
  subnet_id         = module.network.private_subnet_ids["1b"]
  security_group_id = module.security.app_security_group_id
  instance_type     = "t3.micro"
  architecture      = "x86_64"
  user_data         = file("${path.module}/../../../../deploy/user-data.sh")
  ssm_prefix        = "/${local.name}/prod"
}

module "database" {
  source = "../../../modules/database"

  name                = local.name
  subnet_ids          = values(module.network.private_subnet_ids)
  security_group_id   = module.security.rds_security_group_id
  instance_class      = "db.t4g.micro"
  db_name             = "pharmacore"
  db_username         = "pharmacore"
  multi_az            = false
  availability_zone   = "${var.region}b"
  deletion_protection = false # set true during a session while RDS is running
}

module "registry" {
  source = "../../../modules/registry"

  repository_name = "${local.name}-api"
}

module "edge" {
  source = "../../../modules/edge"

  name                    = local.name
  bucket_name             = "${local.name}-web-${local.account_id}"
  s3_origin_id            = "${local.name}-web-${local.account_id}.s3.${var.region}.amazonaws.com-mvcjz4pbk0f"
  oac_name                = "oac-${local.name}-web-${local.account_id}.s3.${var.region}.amazon-mvcjzihke0r"
  origin_verify_parameter = "/${local.name}/lab/ORIGIN_VERIFY"
}

module "ansible_transfer" {
  source = "../../../modules/ansible-transfer"

  bucket_name = "${local.name}-ansible-${local.account_id}"
}

module "github_oidc" {
  source = "../../../modules/github-oidc"

  name   = local.name
  region = var.region
  github_subjects = [
    "repo:Sreerajraveendran@186459430/Pharma@1409210444:ref:refs/heads/main",
    "repo:Sreerajraveendran/Pharma:ref:refs/heads/main",
  ]
  policy_name         = "delpoy" # console typo; renaming would recreate the policy
  frontend_bucket_arn = module.edge.bucket_arn
  distribution_arn    = module.edge.distribution_arn
  ecr_repository_arn  = module.registry.repository_arn
  lab_instance_arns   = [module.app_server.instance_arn, module.network.nat_instance_arn]
  app_instance_arn    = module.app_server.instance_arn
  db_arn              = module.database.arn
  ansible_bucket_arn  = module.ansible_transfer.bucket_arn
}

module "operations" {
  source = "../../../modules/operations"

  name             = local.name
  account_id       = local.account_id
  ssm_prefix       = "/${local.name}/prod"
  app_settings     = var.app_settings
  app_instance_id  = module.app_server.instance_id
  app_instance_arn = module.app_server.instance_arn
  nat_instance_id  = module.network.nat_instance_id
  nat_instance_arn = module.network.nat_instance_arn
  db_identifier    = module.database.identifier
  db_arn           = module.database.arn
  alert_email      = var.alert_email
  budget_name      = "My Zero-Spend Budget"
  budget_start     = "2026-09-01_00:00"
}
