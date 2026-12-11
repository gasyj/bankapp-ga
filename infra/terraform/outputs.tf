# -----------------------------------------------------------------------------
# Values other parts of the stack needed after apply.
# -----------------------------------------------------------------------------

output "vpc_id" {
  description = "ID of the BankApp VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "IP range of the BankApp VPC"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs by AZ letter (for the ALB and NAT gateways)"
  value       = { for k, s in aws_subnet.public : k => s.id }
}

output "private_subnet_ids" {
  description = "Private subnet IDs by AZ letter (for servers and databases)"
  value       = { for k, s in aws_subnet.private : k => s.id }
}

output "internet_gateway_id" {
  description = "ID of the internet gateway (target of the public route table)"
  value       = aws_internet_gateway.main.id
}

output "nat_public_ips" {
  description = "Public IP(s) the private subnets use to reach the internet, by AZ letter"
  value       = { for k, eip in aws_eip.nat : k => eip.public_ip }
}

output "security_group_ids" {
  description = "Security group IDs by role (alb, jenkins, app-prod, db-prod, ...)"
  value       = { for k, sg in aws_security_group.main : k => sg.id }
}

output "key_pair_name" {
  description = "EC2 key pair name to use when launching instances"
  value       = aws_key_pair.main.key_name
}

output "key_pair_fingerprint" {
  description = "Fingerprint AWS computed for the uploaded public key"
  value       = aws_key_pair.main.fingerprint
}

output "bastion_public_ip" {
  description = "Public IP of the bastion (changes on every rebuild)"
  value       = aws_instance.bastion.public_ip
}

output "bastion_ssh_command" {
  description = "Command to SSH to the bastion"
  value       = "ssh -i ~/.ssh/bankapp ec2-user@${aws_instance.bastion.public_ip}"
}

output "ansible_private_ip" {
  description = "Private IP of the Ansible server (no public IP)"
  value       = aws_instance.ansible.private_ip
}

output "ansible_ssh_command" {
  description = "SSH to the Ansible server through the bastion"
  value       = "ssh -J ec2-user@${aws_instance.bastion.public_ip} ec2-user@${aws_instance.ansible.private_ip}"
}

output "ansible_public_key_parameter" {
  description = "SSM parameter where the Ansible server saves its public key"
  value       = aws_ssm_parameter.ansible_public_key.name
}

output "app_asg_names" {
  description = "Auto Scaling group for each environment's Docker hosts"
  value       = { for env, asg in aws_autoscaling_group.app : env => asg.name }
}

output "jenkins_instance_id" {
  description = "Jenkins server's instance ID (used for the SSM tunnel)"
  value       = aws_instance.jenkins.id
}

output "jenkins_tunnel_command" {
  description = "Opens Jenkins on http://localhost:8080 through SSM (no SSH, no open port)"
  value       = "aws ssm start-session --target ${aws_instance.jenkins.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=8080,localPortNumber=8080 --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "jenkins_password_command" {
  description = "Shows the Jenkins admin password from Secrets Manager"
  value       = "aws secretsmanager get-secret-value --secret-id ${aws_secretsmanager_secret.jenkins_admin.name} --query SecretString --output text --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "sonarqube_tunnel_command" {
  description = "Opens SonarQube on http://localhost:9000 through SSM"
  value       = "aws ssm start-session --target ${aws_instance.sonarqube.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=9000,localPortNumber=9000 --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "sonarqube_password_command" {
  description = "Shows the SonarQube admin password from Secrets Manager"
  value       = "aws secretsmanager get-secret-value --secret-id ${aws_secretsmanager_secret.sonarqube_admin.name} --query SecretString --output text --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "nexus_tunnel_command" {
  description = "Opens Nexus on http://localhost:8081 through SSM"
  value       = "aws ssm start-session --target ${aws_instance.nexus.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=8081,localPortNumber=8081 --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "nexus_password_command" {
  description = "Shows the Nexus admin password from Secrets Manager"
  value       = "aws secretsmanager get-secret-value --secret-id ${aws_secretsmanager_secret.nexus_admin.name} --query SecretString --output text --profile ${var.aws_profile} --region ${var.aws_region}"
}

output "nexus_registry" {
  description = "Docker registry address (private network only)"
  value       = local.nexus_registry
}

output "db_endpoints" {
  description = "RDS MySQL address for each environment (private network only)"
  value       = { for env, db in module.db : env => db.address }
}

output "db_secret_arns" {
  description = "Secrets Manager secret holding each database's admin login (made and kept by AWS)"
  value       = { for env, db in module.db : env => db.secret_arn }
}
