# PostgreSQL in the private subnets. The master password is NOT managed here: it lives in the
# DATABASE_URL SecureString in Parameter Store, so it never ends up in code or state diffs.

resource "aws_db_subnet_group" "private" {
  name        = "${var.name}-private"
  description = "Private subnets for ${var.name}-db."
  subnet_ids  = var.subnet_ids
}

resource "aws_db_instance" "main" {
  identifier     = "${var.name}-db"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = 0 # storage autoscaling off
  storage_type          = "gp2"
  storage_encrypted     = true

  db_name  = var.db_name
  username = var.db_username

  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [var.security_group_id]
  publicly_accessible    = false
  multi_az               = var.multi_az
  availability_zone      = var.multi_az ? null : var.availability_zone
  parameter_group_name   = var.parameter_group_name

  backup_retention_period      = var.backup_retention_days
  auto_minor_version_upgrade   = true
  copy_tags_to_snapshot        = true
  performance_insights_enabled = false
  monitoring_interval          = 0

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = false # if it is ever deleted, take a snapshot first
  final_snapshot_identifier = "${var.name}-db-final"

  lifecycle {
    prevent_destroy = true # any plan that would delete the database fails
    ignore_changes  = [password]
  }
}
