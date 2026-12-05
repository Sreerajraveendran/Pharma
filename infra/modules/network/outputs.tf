output "private_subnet_ids" {
  description = "AZ suffix => subnet ID"
  value       = { for k, s in aws_subnet.private : k => s.id }
}

output "nat_instance_id" {
  value = aws_instance.nat.id
}

output "nat_instance_arn" {
  value = aws_instance.nat.arn
}
