output "alb_dns_name" {
  description = "Lab control -> start points CloudFront's alb-api origin at this"
  value       = module.alb.dns_name
}
