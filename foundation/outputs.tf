output "account_id" {
  value = data.aws_caller_identity.me.account_id
}

output "console_sign_in_url" {
  value = "https://${data.aws_caller_identity.me.account_id}.signin.aws.amazon.com/console"
}

output "jenkins_url" {
  value = "http://${aws_eip.jenkins.public_ip}:8080"
}

output "jenkins_ip" {
  description = "<JENKINS_IP> in the FinApp doc"
  value       = aws_eip.jenkins.public_ip
}

output "jenkins_private_ip" {
  description = "<JENKINS_PRIVATE_IP> in the FinApp doc"
  value       = aws_instance.jenkins.private_ip
}

output "agent_ip" {
  description = "<AGENT_IP> in the FinApp doc: allow it in api_allowed_cidrs and the overlays"
  value       = aws_eip.tf_agent.public_ip
}

output "instance_ids" {
  value = {
    jenkins  = aws_instance.jenkins.id
    tf_agent = aws_instance.tf_agent.id
  }
}

output "tf_agent_role_arn" {
  value = aws_iam_role.tf_agent.arn
}

output "admin_user_arns" {
  description = "Use one as <ADMIN_ROLE_ARN>-style admin_role_arn in the FinApp env tfvars (EKS access entries accept IAM users too)"
  value       = [for name, group in var.users : aws_iam_user.this[name].arn if group == "admins"]
}

output "initial_passwords" {
  description = "One-time console passwords; each user must change theirs at first sign-in"
  value       = { for name, p in aws_iam_user_login_profile.this : name => p.password }
  sensitive   = true
}
