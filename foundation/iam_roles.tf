# Machine access: instance roles for the two EC2 servers. No access keys.

data "aws_caller_identity" "me" {}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# ---------- Jenkins controller: Session Manager only, no AWS permissions ----------

resource "aws_iam_role" "jenkins_controller" {
  name               = "jenkins-controller-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy_attachment" "jenkins_controller_ssm" {
  role       = aws_iam_role.jenkins_controller.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "jenkins_controller" {
  name = "jenkins-controller-profile"
  role = aws_iam_role.jenkins_controller.name
}

# ---------- tf-agent: the only machine that changes AWS ----------

resource "aws_iam_role" "tf_agent" {
  name               = "tf-agent-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy_attachment" "tf_agent_managed" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore", # browser shell
    "arn:aws:iam::aws:policy/PowerUserAccess",              # every service except IAM and Organizations
  ])
  role       = aws_iam_role.tf_agent.name
  policy_arn = each.value
}

# IAM changes limited to finapp-* roles and policies, plus the EKS OIDC providers IRSA needs
resource "aws_iam_role_policy" "tf_agent_finapp_iam" {
  name = "finapp-iam"
  role = aws_iam_role.tf_agent.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ProjectRolesAndPolicies"
        Effect = "Allow"
        Action = [
          "iam:CreateRole", "iam:DeleteRole", "iam:GetRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
          "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:GetRolePolicy", "iam:DeleteRolePolicy",
          "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:AttachRolePolicy", "iam:DetachRolePolicy",
          "iam:ListInstanceProfilesForRole", "iam:PassRole",
          "iam:CreatePolicy", "iam:DeletePolicy", "iam:GetPolicy", "iam:GetPolicyVersion", "iam:ListPolicyVersions",
          "iam:CreatePolicyVersion", "iam:DeletePolicyVersion", "iam:TagPolicy", "iam:UntagPolicy",
        ]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.me.account_id}:role/finapp-*",
          "arn:aws:iam::${data.aws_caller_identity.me.account_id}:policy/finapp-*",
        ]
      },
      {
        Sid    = "ProjectInstanceProfiles"
        Effect = "Allow"
        Action = [
          "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:GetInstanceProfile",
          "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile",
          "iam:TagInstanceProfile", "iam:UntagInstanceProfile",
        ]
        Resource = "arn:aws:iam::${data.aws_caller_identity.me.account_id}:instance-profile/finapp-*"
      },
      {
        Sid      = "ReadAgentRole"
        Effect   = "Allow"
        Action   = "iam:GetRole"
        Resource = "arn:aws:iam::${data.aws_caller_identity.me.account_id}:role/tf-agent-role"
      },
      {
        Sid      = "ReadServiceLinkedRoles"
        Effect   = "Allow"
        Action   = ["iam:GetRole"]
        Resource = [
          "arn:aws:iam::${data.aws_caller_identity.me.account_id}:role/aws-service-role/*",
          "arn:aws:iam::${data.aws_caller_identity.me.account_id}:role/AWSServiceRoleFor*",
        ]
      },
      {
        Sid    = "EksOidcProviders"
        Effect = "Allow"
        Action = [
          "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider", "iam:GetOpenIDConnectProvider",
          "iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider",
        ]
        Resource = "arn:aws:iam::${data.aws_caller_identity.me.account_id}:oidc-provider/oidc.eks.${var.region}.amazonaws.com/*"
      },
      {
        Sid      = "ServiceLinkedRoles"
        Effect   = "Allow"
        Action   = "iam:CreateServiceLinkedRole"
        Resource = "*"
      },
      {
        Sid      = "ReadAwsManagedPolicies"
        Effect   = "Allow"
        Action   = ["iam:GetPolicy", "iam:GetPolicyVersion"]
        Resource = "arn:aws:iam::aws:policy/*"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "tf_agent" {
  name = "tf-agent-profile"
  role = aws_iam_role.tf_agent.name
}
