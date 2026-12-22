# The two servers live in the default VPC; each FinApp environment gets its own VPC later.

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "default-for-az"
    values = ["true"]
  }
}

# GitHub publishes the IP ranges its webhooks come from
data "http" "github_meta" {
  url             = "https://api.github.com/meta"
  request_headers = { Accept = "application/json" }
}

locals {
  subnet_id         = sort(data.aws_subnets.default.ids)[0]
  github_hook_cidrs = [for c in jsondecode(data.http.github_meta.response_body).hooks : c if !strcontains(c, ":")]
}

# ---------- tf-agent: no inbound at all; it connects out to Jenkins ----------

resource "aws_security_group" "tf_agent" {
  name        = "tf-agent-sg"
  description = "Terraform server / Jenkins agent: no inbound"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_egress_rule" "tf_agent_all" {
  security_group_id = aws_security_group.tf_agent.id
  description       = "All outbound (AWS APIs, GitHub, registries, Jenkins)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------- Jenkins controller: 8080 from you, the agent and GitHub webhooks ----------

resource "aws_security_group" "jenkins_controller" {
  name        = "jenkins-controller-sg"
  description = "Jenkins UI and webhooks"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_from_you" {
  security_group_id = aws_security_group.jenkins_controller.id
  description       = "Jenkins UI from your IP"
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
  cidr_ipv4         = var.your_ip_cidr
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_from_agent" {
  security_group_id            = aws_security_group.jenkins_controller.id
  description                  = "Agent WebSocket connection"
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
  referenced_security_group_id = aws_security_group.tf_agent.id
}

resource "aws_vpc_security_group_ingress_rule" "jenkins_from_github" {
  for_each          = toset(local.github_hook_cidrs)
  security_group_id = aws_security_group.jenkins_controller.id
  description       = "GitHub webhooks"
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_egress_rule" "jenkins_all" {
  security_group_id = aws_security_group.jenkins_controller.id
  description       = "All outbound (plugins, GitHub API)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
