output "instance_id" {
  description = "Instance id. Used by `make up` / `make down`."
  value       = aws_instance.lab.id
}

output "public_ip" {
  description = "Public IP. Changes on every stop/start — re-read it rather than caching."
  value       = aws_instance.lab.public_ip
}


output "availability_zone" {
  description = "AZ the node landed in."
  value       = aws_instance.lab.availability_zone
}

output "ssh_command" {
  description = "Ready-to-paste SSH command."
  value       = "ssh -i ~/.ssh/lab-key ubuntu@${aws_instance.lab.public_ip}"
}
