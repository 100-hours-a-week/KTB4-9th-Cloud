output "instance_id" {
  description = "SSM managed node used by the k6 lifecycle scripts"
  value       = aws_instance.runner.id
}

output "public_ip" {
  description = "Ephemeral public IPv4 address of the load generator"
  value       = aws_instance.runner.public_ip
}
