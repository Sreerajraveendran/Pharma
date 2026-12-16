output "app_url" {
  value = "https://${module.edge.domain_name}/"
}

output "frontend_bucket" {
  value = module.edge.bucket_name
}

output "ecr_repository_url" {
  value = module.registry.repository_url
}

output "db_endpoint" {
  value = module.database.endpoint
}

output "ansible_bucket" {
  description = "Scratch bucket for Ansible's SSM connection (GitHub variable ANSIBLE_SSM_BUCKET)"
  value       = module.ansible_transfer.bucket_name
}
