# Human access: IAM users in three groups. No access keys are ever created;
# people use the console (with MFA) and `aws login` for temporary CLI credentials.

resource "aws_iam_account_password_policy" "strict" {
  minimum_password_length        = 14
  require_lowercase_characters   = true
  require_uppercase_characters   = true
  require_numbers                = true
  require_symbols                = true
  allow_users_to_change_password = true
  password_reuse_prevention      = 5
  max_password_age               = 90
}

locals {
  group_policies = {
    admins = [
      "arn:aws:iam::aws:policy/AdministratorAccess",
    ]
    developers = [
      "arn:aws:iam::aws:policy/ReadOnlyAccess",
      "arn:aws:iam::aws:policy/SignInLocalDevelopmentAccess", # allows `aws login`
    ]
    readonly = [
      "arn:aws:iam::aws:policy/job-function/ViewOnlyAccess",
      "arn:aws:iam::aws:policy/SignInLocalDevelopmentAccess",
    ]
  }

  # One entry per group/policy pair, e.g. "developers|arn:...ReadOnlyAccess"
  group_policy_pairs = {
    for pair in flatten([
      for group, arns in local.group_policies : [
        for arn in arns : { group = group, arn = arn }
      ]
    ]) : "${pair.group}|${pair.arn}" => pair
  }
}

resource "aws_iam_group" "this" {
  for_each = local.group_policies
  name     = "finapp-${each.key}"
}

resource "aws_iam_group_policy_attachment" "this" {
  for_each   = local.group_policy_pairs
  group      = aws_iam_group.this[each.value.group].name
  policy_arn = each.value.arn
}

# Every user may change their own password and manage their own MFA device, nothing more
resource "aws_iam_policy" "self_manage_credentials" {
  name        = "finapp-self-manage-credentials"
  description = "Lets IAM users change their own password and manage their own virtual MFA device"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ViewAccountInfo"
        Effect   = "Allow"
        Action   = ["iam:GetAccountPasswordPolicy", "iam:ListVirtualMFADevices"]
        Resource = "*"
      },
      {
        Sid      = "ManageOwnPassword"
        Effect   = "Allow"
        Action   = ["iam:ChangePassword", "iam:GetUser", "iam:GetLoginProfile"]
        Resource = "arn:aws:iam::*:user/$${aws:username}"
      },
      {
        Sid      = "CreateOwnVirtualMFA"
        Effect   = "Allow"
        Action   = ["iam:CreateVirtualMFADevice"]
        Resource = "arn:aws:iam::*:mfa/*"
      },
      {
        Sid      = "ManageOwnUserMFA"
        Effect   = "Allow"
        Action   = ["iam:EnableMFADevice", "iam:ListMFADevices", "iam:ResyncMFADevice", "iam:DeactivateMFADevice"]
        Resource = "arn:aws:iam::*:user/$${aws:username}"
      },
    ]
  })
}

resource "aws_iam_group_policy_attachment" "self_manage" {
  for_each   = aws_iam_group.this
  group      = each.value.name
  policy_arn = aws_iam_policy.self_manage_credentials.arn
}

resource "aws_iam_user" "this" {
  for_each      = var.users
  name          = each.key
  force_destroy = true # lets terraform destroy remove users that have MFA devices
  tags          = { Group = each.value }
}

resource "aws_iam_user_group_membership" "this" {
  for_each = var.users
  user     = aws_iam_user.this[each.key].name
  groups   = [aws_iam_group.this[each.value].name]
}

# Console password, which must be changed at first sign-in.
# It is stored in the (encrypted) state; read it once with:
#   terraform output -json initial_passwords
resource "aws_iam_user_login_profile" "this" {
  for_each                = var.users
  user                    = aws_iam_user.this[each.key].name
  password_length         = 20
  password_reset_required = true

  lifecycle {
    # After the user changes their password, Terraform must not try to reset it
    ignore_changes = [password_length, password_reset_required]
  }
}
