# The Jenkins controller and the Terraform server (Jenkins agent).
# Both: Amazon Linux 2023, no SSH key, IMDSv2 only, encrypted disk, Session Manager for shell access.

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "jenkins" {
  ami                         = data.aws_ssm_parameter.al2023.insecure_value
  instance_type               = var.jenkins_instance_type
  subnet_id                   = local.subnet_id
  vpc_security_group_ids      = [aws_security_group.jenkins_controller.id]
  iam_instance_profile        = aws_iam_instance_profile.jenkins_controller.name
  associate_public_ip_address = true
  user_data                   = file("${path.module}/userdata/jenkins-controller.sh")

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "jenkins" }

  lifecycle {
    # New AMI releases or script edits must not replace a running server
    ignore_changes = [ami, user_data]
  }
}

resource "aws_eip" "jenkins" {
  domain   = "vpc"
  instance = aws_instance.jenkins.id
  tags     = { Name = "jenkins" }
}

resource "aws_instance" "tf_agent" {
  ami                         = data.aws_ssm_parameter.al2023.insecure_value
  instance_type               = var.agent_instance_type
  subnet_id                   = local.subnet_id
  vpc_security_group_ids      = [aws_security_group.tf_agent.id]
  iam_instance_profile        = aws_iam_instance_profile.tf_agent.name
  associate_public_ip_address = true
  user_data = templatefile("${path.module}/userdata/tf-agent.sh.tftpl", {
    controller_ip = aws_instance.jenkins.private_ip
  })

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
    encrypted   = true
  }

  tags = { Name = "tf-agent" }

  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

resource "aws_eip" "tf_agent" {
  domain   = "vpc"
  instance = aws_instance.tf_agent.id
  tags     = { Name = "tf-agent" }
}
