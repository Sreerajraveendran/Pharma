output "alb_security_group_id" {
  value = aws_security_group.alb.id
}

output "app_security_group_id" {
  value = aws_security_group.ec2.id
}

output "nat_security_group_id" {
  value = aws_security_group.nat.id
}

output "rds_security_group_id" {
  value = aws_security_group.rds.id
}
