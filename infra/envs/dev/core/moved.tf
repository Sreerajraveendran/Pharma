# One-time record of the 2026-12 restructure: infra/base (flat) -> modules. Each block tells
# Terraform a resource only changed its address, so it is NOT destroyed and recreated.
# Keep these until every copy of the state has been applied once, then they can be deleted.

# security
moved {
  from = aws_security_group.alb
  to   = module.security.aws_security_group.alb
}
moved {
  from = aws_security_group.ec2
  to   = module.security.aws_security_group.ec2
}
moved {
  from = aws_security_group.nat
  to   = module.security.aws_security_group.nat
}
moved {
  from = aws_security_group.rds
  to   = module.security.aws_security_group.rds
}
moved {
  from = aws_vpc_security_group_ingress_rule.alb_from_cloudfront
  to   = module.security.aws_vpc_security_group_ingress_rule.alb_from_cloudfront
}
moved {
  from = aws_vpc_security_group_egress_rule.alb_all
  to   = module.security.aws_vpc_security_group_egress_rule.alb_all
}
moved {
  from = aws_vpc_security_group_ingress_rule.ec2_from_alb
  to   = module.security.aws_vpc_security_group_ingress_rule.ec2_from_alb
}
moved {
  from = aws_vpc_security_group_egress_rule.ec2_all
  to   = module.security.aws_vpc_security_group_egress_rule.ec2_all
}
moved {
  from = aws_vpc_security_group_ingress_rule.nat_from_ec2
  to   = module.security.aws_vpc_security_group_ingress_rule.nat_from_ec2
}
moved {
  from = aws_vpc_security_group_egress_rule.nat_all
  to   = module.security.aws_vpc_security_group_egress_rule.nat_all
}
moved {
  from = aws_vpc_security_group_ingress_rule.rds_from_ec2
  to   = module.security.aws_vpc_security_group_ingress_rule.rds_from_ec2
}
moved {
  from = aws_vpc_security_group_egress_rule.rds_all
  to   = module.security.aws_vpc_security_group_egress_rule.rds_all
}

# network (subnets and associations became for_each, keyed by AZ suffix)
moved {
  from = aws_subnet.private_1a
  to   = module.network.aws_subnet.private["1a"]
}
moved {
  from = aws_subnet.private_1b
  to   = module.network.aws_subnet.private["1b"]
}
moved {
  from = aws_route_table.private
  to   = module.network.aws_route_table.private
}
moved {
  from = aws_route_table_association.private_1a
  to   = module.network.aws_route_table_association.private["1a"]
}
moved {
  from = aws_route_table_association.private_1b
  to   = module.network.aws_route_table_association.private["1b"]
}
moved {
  from = aws_route.private_default
  to   = module.network.aws_route.private_default
}
moved {
  from = aws_instance.nat
  to   = module.network.aws_instance.nat
}
moved {
  from = aws_iam_role.nat
  to   = module.network.aws_iam_role.nat
}
moved {
  from = aws_iam_role_policy_attachment.nat_ssm
  to   = module.network.aws_iam_role_policy_attachment.nat_ssm
}
moved {
  from = aws_iam_instance_profile.nat
  to   = module.network.aws_iam_instance_profile.nat
}

# app server
moved {
  from = aws_instance.app
  to   = module.app_server.aws_instance.app
}
moved {
  from = aws_iam_role.ec2
  to   = module.app_server.aws_iam_role.ec2
}
moved {
  from = aws_iam_role_policy_attachment.ec2_ssm
  to   = module.app_server.aws_iam_role_policy_attachment.ec2_ssm
}
moved {
  from = aws_iam_role_policy_attachment.ec2_ecr
  to   = module.app_server.aws_iam_role_policy_attachment.ec2_ecr
}
moved {
  from = aws_iam_role_policy.ec2_app_params
  to   = module.app_server.aws_iam_role_policy.ec2_app_params
}
moved {
  from = aws_iam_role_policy.ec2_cloudwatch_logs
  to   = module.app_server.aws_iam_role_policy.ec2_cloudwatch_logs
}
moved {
  from = aws_iam_instance_profile.ec2
  to   = module.app_server.aws_iam_instance_profile.ec2
}

# database
moved {
  from = aws_db_subnet_group.private
  to   = module.database.aws_db_subnet_group.private
}
moved {
  from = aws_db_instance.main
  to   = module.database.aws_db_instance.main
}

# registry
moved {
  from = aws_ecr_repository.api
  to   = module.registry.aws_ecr_repository.api
}
moved {
  from = aws_ecr_lifecycle_policy.api
  to   = module.registry.aws_ecr_lifecycle_policy.api
}

# edge
moved {
  from = aws_s3_bucket.web
  to   = module.edge.aws_s3_bucket.web
}
moved {
  from = aws_s3_bucket_public_access_block.web
  to   = module.edge.aws_s3_bucket_public_access_block.web
}
moved {
  from = aws_s3_bucket_policy.web
  to   = module.edge.aws_s3_bucket_policy.web
}
moved {
  from = aws_cloudfront_origin_access_control.web
  to   = module.edge.aws_cloudfront_origin_access_control.web
}
moved {
  from = aws_cloudfront_function.spa_rewrite
  to   = module.edge.aws_cloudfront_function.spa_rewrite
}
moved {
  from = aws_cloudfront_response_headers_policy.security
  to   = module.edge.aws_cloudfront_response_headers_policy.security
}
moved {
  from = aws_cloudfront_distribution.main
  to   = module.edge.aws_cloudfront_distribution.main
}

# github oidc
moved {
  from = aws_iam_openid_connect_provider.github
  to   = module.github_oidc.aws_iam_openid_connect_provider.github
}
moved {
  from = aws_iam_role.gha
  to   = module.github_oidc.aws_iam_role.gha
}
moved {
  from = aws_iam_role_policy.gha_deploy
  to   = module.github_oidc.aws_iam_role_policy.gha_deploy
}

# operations
moved {
  from = aws_ssm_parameter.app
  to   = module.operations.aws_ssm_parameter.app
}
moved {
  from = aws_iam_role.scheduler
  to   = module.operations.aws_iam_role.scheduler
}
moved {
  from = aws_iam_role_policy.scheduler_stop_lab
  to   = module.operations.aws_iam_role_policy.scheduler_stop_lab
}
moved {
  from = aws_scheduler_schedule.stop_ec2
  to   = module.operations.aws_scheduler_schedule.stop_ec2
}
moved {
  from = aws_scheduler_schedule.stop_rds
  to   = module.operations.aws_scheduler_schedule.stop_rds
}
moved {
  from = aws_sns_topic.alerts
  to   = module.operations.aws_sns_topic.alerts
}
moved {
  from = aws_cloudwatch_log_group.api
  to   = module.operations.aws_cloudwatch_log_group.api
}
moved {
  from = aws_cloudwatch_log_group.proxy
  to   = module.operations.aws_cloudwatch_log_group.proxy
}
moved {
  from = aws_cloudwatch_metric_alarm.ec2_cpu_high
  to   = module.operations.aws_cloudwatch_metric_alarm.ec2_cpu_high
}
moved {
  from = aws_cloudwatch_metric_alarm.ec2_cpu_credits_low
  to   = module.operations.aws_cloudwatch_metric_alarm.ec2_cpu_credits_low
}
moved {
  from = aws_cloudwatch_metric_alarm.ec2_status_check
  to   = module.operations.aws_cloudwatch_metric_alarm.ec2_status_check
}
moved {
  from = aws_cloudwatch_metric_alarm.rds_cpu_high
  to   = module.operations.aws_cloudwatch_metric_alarm.rds_cpu_high
}
moved {
  from = aws_cloudwatch_metric_alarm.rds_memory_low
  to   = module.operations.aws_cloudwatch_metric_alarm.rds_memory_low
}
moved {
  from = aws_cloudwatch_metric_alarm.rds_storage_low
  to   = module.operations.aws_cloudwatch_metric_alarm.rds_storage_low
}
moved {
  from = aws_budgets_budget.zero_spend
  to   = module.operations.aws_budgets_budget.zero_spend
}
