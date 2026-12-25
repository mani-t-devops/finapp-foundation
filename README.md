# finapp-foundation

Terraform for everything the FinApp project needs **before** its own pipeline can run:
the state bucket, IAM users and groups, the servers' IAM roles, security groups,
the Jenkins controller, the Terraform server (Jenkins agent) and a cost budget.

You run this repo by hand from VS Code. The FinApp repo (app + dev/preprod/prod
infrastructure) is separate and is run by Jenkins.

```text
finapp-foundation/
├── bootstrap/main.tf              # S3 state bucket (local state, run once)
└── foundation/
    ├── versions.tf                # providers + S3 backend
    ├── variables.tf
    ├── terraform.tfvars.example   # copy to terraform.tfvars (git-ignored)
    ├── iam_users.tf               # password policy, groups, users, self-service MFA
    ├── iam_roles.tf               # jenkins-controller-role, tf-agent-role (+ finapp-iam policy)
    ├── network.tf                 # jenkins-controller-sg, tf-agent-sg (pinned GitHub webhook ranges)
    ├── servers.tf                 # jenkins + tf-agent EC2, Elastic IPs
    ├── budgets.tf                 # monthly budget with email alerts
    ├── outputs.tf
    └── userdata/                  # first-boot install scripts
```

| Group | Policies | For |
| --- | --- | --- |
| `finapp-admins` | AdministratorAccess | You: runs this repo, administers the account |
| `finapp-developers` | ReadOnlyAccess, SignInLocalDevelopmentAccess | Read everything; changes go through PRs and Jenkins |
| `finapp-readonly` | ViewOnlyAccess, SignInLocalDevelopmentAccess | See resources and settings, not data (e.g. a PR reviewer) |

All groups can change their own password and manage their own MFA device.
No access keys are created for anyone: people use the console with MFA, and
`aws login` for temporary CLI credentials.

---

## 0. Prerequisites (your laptop)

- **AWS CLI 2.32.0 or newer** (`aws --version`); `aws login` needs it
- **Terraform 1.11 or newer** (`terraform -version`)
- VS Code with the HashiCorp Terraform extension, and Git
- A new **private** GitHub repo called `finapp-foundation`; clone it, copy these files in, commit

Commands below are for macOS/Linux terminals. In PowerShell, replace
`export AWS_PROFILE=x` with `$env:AWS_PROFILE="x"`.

## 1. Secure root (console, once)

Sign in to the AWS console as root and add **MFA** to the root user
(*Security credentials → Assign MFA device*). Create no root access keys.

## 2. First run as root, through `aws login`

The very first apply has to create the IAM users, so it runs as root, once.
`aws login` gives the CLI short-lived credentials from your console sign-in.

```bash
aws login --profile finapp-root          # browser opens: sign in as root with MFA; region us-east-2
```

Terraform reads credentials through the CLI. Add this profile to `~/.aws/config`:

```ini
[profile finapp-tf]
credential_process = aws configure export-credentials --profile finapp-root --format process
region = us-east-2
```

```bash
export AWS_PROFILE=finapp-tf
aws sts get-caller-identity              # arn ...:root
```

## 3. Create the state bucket

```bash
cd bootstrap
terraform init
terraform apply                          # type yes; note state_bucket
cd ..
```

Keep `bootstrap/terraform.tfstate` somewhere safe (it is git-ignored).

## 4. Create the foundation

```bash
cd foundation
cp terraform.tfvars.example terraform.tfvars    # fill in your IP, users and email
terraform init -backend-config="bucket=$(terraform -chdir=../bootstrap output -raw state_bucket)"
terraform plan -out=tfplan                       # review: users, groups, roles, SGs, 2 servers, 2 EIPs, budget
terraform apply tfplan
terraform output                                 # note jenkins_ip, jenkins_private_ip, agent_ip
terraform output -json initial_passwords         # one-time console passwords
```

Confirm the budget email that AWS sends to `budget_email`.

## 5. Switch from root to your IAM user

1. Open `console_sign_in_url` from the outputs, sign in as your admin user with
   the initial password, set a new password, then add an **MFA device**
   (*IAM → Users → you → Security credentials → Assign MFA device*).
2. Log the CLI in as that user and point Terraform at it:
   ```bash
   aws login --profile finapp-admin         # sign in as your IAM user, region us-east-2
   ```
   In `~/.aws/config`, change the `finapp-tf` profile to export from `finapp-admin`:
   ```ini
   [profile finapp-tf]
   credential_process = aws configure export-credentials --profile finapp-admin --format process
   region = us-east-2
   ```
3. Stop using root:
   ```bash
   aws logout --profile finapp-root
   aws sts get-caller-identity              # arn ...:user/<your-name>
   terraform plan                           # should show no changes
   ```
4. Give the other users their initial passwords privately. They change them at
   first sign-in and add their own MFA.

Credentials from `aws login` last up to 12 hours; run `aws login --profile finapp-admin` again when they expire.

## 6. Finish Jenkins (about 5 minutes after the apply)

The servers install everything at first boot. Check progress in the console:
*EC2 → instance → Connect → Session Manager*, then `sudo cloud-init status --wait`.

**Controller** (`jenkins`): in Session Manager run
`sudo cat /var/lib/jenkins/secrets/initialAdminPassword`, open `jenkins_url`, then:
install the suggested plugins, create the user `admin`, set the Jenkins URL to
`http://<jenkins_ip>:8080/`, install **Pipeline Graph View**, and set the
Built-In Node's executors to **0**.

**Agent** (`tf-agent`): in Jenkins, *Manage Jenkins → Nodes → New node* → `tf-agent`,
Permanent Agent, 2 executors, remote root `/home/jenkins/agent`, label `terraform`,
"Only build jobs with label expressions matching this node", launch method
"Launch agent by connecting it to the controller" with **Use WebSocket** ticked.
Save, copy the secret from the node page, then on `tf-agent` (Session Manager):

```bash
sudo bash -c 'umask 077; echo "<SECRET>" > /home/jenkins/agent-secret; chown jenkins:jenkins /home/jenkins/agent-secret'
sudo systemctl enable --now jenkins-agent
sudo -u jenkins aws sts get-caller-identity   # assumed-role/tf-agent-role/...
```

The node page should show `tf-agent` as connected.

## 7. Hand-over to the FinApp repo

Use these outputs in the FinApp project:

| FinApp placeholder | Foundation output |
| --- | --- |
| `<JENKINS_IP>` | `jenkins_ip` |
| `<JENKINS_PRIVATE_IP>` | `jenkins_private_ip` |
| `<AGENT_IP>` | `agent_ip` |
| `admin_role_arn` (env tfvars) | your ARN from `admin_user_arns` (EKS access entries accept IAM users) |
| State bucket | `state_bucket` from `bootstrap` |

Then continue with the FinApp doc from **Part 5** (repo branches and GitHub rules).

## Daily use

```bash
cd foundation
IDS=$(terraform output -json instance_ids | jq -r '.[]')
aws ec2 start-instances --instance-ids $IDS     # start of session
aws ec2 stop-instances  --instance-ids $IDS     # end of session
```

Stopped servers cost only their disks and the two Elastic IPs
(public IPv4 addresses are billed even while the instances are stopped).

## Changing things

Edit, then `terraform plan -out=tfplan` and `terraform apply tfplan`:

- **New person:** add them to `users` in `terraform.tfvars`.
- **Your IP changed:** update `your_ip_cidr` (Jenkins UI access).
- **GitHub changed its webhook ranges:** update `github_hook_cidrs` in `foundation/network.tf` from `https://api.github.com/meta`, then plan and apply.

## Tear-down

Destroy the FinApp environments first (they depend on `tf-agent-role`), then:

```bash
cd foundation && terraform destroy
```

This removes users, roles, security groups, servers and the budget. The state
bucket stays (`prevent_destroy`); delete it last, by hand, only if you're finished
with the project.
