#!/usr/bin/env bash
# sync-ips.sh: keep IPs, account ID and admin ARN in step after a foundation rebuild.
#
# What it does, in order:
#   1. Your public IP  -> foundation/terraform.tfvars (your_ip_cidr), then plan/apply on request
#   2. Reads foundation outputs: account_id, agent_ip, admin_user_arns, jenkins_url
#   3. FinApp repo, on a new branch from develop:
#        infra/envs/*/terraform.tfvars   api_allowed_cidrs, admin_role_arn
#        infra/envs/*/backend.tf          state bucket name
#        infra/global/main.tf             state bucket name
#        k8s/overlays/*/kustomization.yaml ALB inbound-cidrs
#      then commits, pushes and opens a PR into develop (with gh) or prints the link.
#
# Usage (from anywhere):
#   ./scripts/sync-ips.sh                 do everything, asking before apply and push
#   ./scripts/sync-ips.sh --dry-run       show what would change, change nothing
#   ./scripts/sync-ips.sh --yes           no questions (apply foundation, push, open PR)
#   ./scripts/sync-ips.sh --skip-foundation   only update the FinApp repo
#   ./scripts/sync-ips.sh --admin mani    pick which admin user's ARN to use
#   ./scripts/sync-ips.sh --finapp ../finapp  path to the FinApp repo (default: ../finapp)
#
# Needs: terraform, jq, git, curl. Optional: gh (opens the PR for you).

set -euo pipefail

# ---------- paths and options ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FOUNDATION_DIR="$REPO_ROOT/foundation"
FINAPP_DIR="$(cd "$REPO_ROOT/.." && pwd)/finapp"
ADMIN_NAME=""
DRY_RUN=false
ASSUME_YES=false
SKIP_FOUNDATION=false
BASE_BRANCH="develop"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)         DRY_RUN=true ;;
    --yes|-y)          ASSUME_YES=true ;;
    --skip-foundation) SKIP_FOUNDATION=true ;;
    --admin)           ADMIN_NAME="${2:?--admin needs a user name}"; shift ;;
    --finapp)          FINAPP_DIR="$(cd "${2:?--finapp needs a path}" && pwd)"; shift ;;
    --base)            BASE_BRANCH="${2:?--base needs a branch}"; shift ;;
    -h|--help)         sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

# ---------- helpers ----------
c_bold=$'\033[1m'; c_green=$'\033[32m'; c_yellow=$'\033[33m'; c_red=$'\033[31m'; c_off=$'\033[0m'
step() { echo; echo "${c_bold}==> $*${c_off}"; }
ok()   { echo "${c_green}✓${c_off} $*"; }
warn() { echo "${c_yellow}!${c_off} $*"; }
die()  { echo "${c_red}✗ $*${c_off}" >&2; exit 1; }

confirm() {
  $ASSUME_YES && return 0
  local reply
  read -r -p "$1 [y/N] " reply
  [[ "$reply" =~ ^[Yy]$ ]]
}

# In-place edit that works the same on macOS and Linux (BSD vs GNU sed differ)
edit() {  # edit <perl expression> <file>
  perl -pi -e "$1" "$2"
}

is_ipv4() { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }

# ---------- prerequisites ----------
step "Checking tools"
for t in terraform jq git curl perl; do
  command -v "$t" >/dev/null 2>&1 || die "$t is not installed (brew install $t)"
done
ok "terraform, jq, git, curl, perl found"
[[ -f "$FOUNDATION_DIR/terraform.tfvars" ]] || die "No $FOUNDATION_DIR/terraform.tfvars. Run this from the finapp-foundation repo."
[[ -d "$FINAPP_DIR/.git" ]] || die "FinApp repo not found at $FINAPP_DIR. Pass --finapp <path>."
ok "foundation: $FOUNDATION_DIR"
ok "finapp:     $FINAPP_DIR"

# ---------- 1. your public IP -> foundation ----------
step "Your public IP"
MY_IP="$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')" \
  || die "Could not read your IP from checkip.amazonaws.com"
is_ipv4 "$MY_IP" || die "Unexpected IP value: '$MY_IP'"
ok "Your IP is $MY_IP"

CURRENT_CIDR="$(sed -n 's/^[[:space:]]*your_ip_cidr[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$FOUNDATION_DIR/terraform.tfvars")"

if $SKIP_FOUNDATION; then
  warn "Skipping foundation (--skip-foundation)"
elif [[ "$CURRENT_CIDR" == "$MY_IP/32" ]]; then
  ok "foundation/terraform.tfvars already allows $MY_IP/32"
else
  warn "foundation allows ${CURRENT_CIDR:-nothing}, but your IP is $MY_IP"
  if $DRY_RUN; then
    warn "dry run: would set your_ip_cidr = \"$MY_IP/32\" and apply"
  else
    if grep -q '^[[:space:]]*your_ip_cidr' "$FOUNDATION_DIR/terraform.tfvars"; then
      edit "s|^(\\s*your_ip_cidr\\s*=\\s*)\"[^\"]*\"|\${1}\"$MY_IP/32\"|" "$FOUNDATION_DIR/terraform.tfvars"
    else
      echo "your_ip_cidr = \"$MY_IP/32\"" >> "$FOUNDATION_DIR/terraform.tfvars"
    fi
    ok "Updated your_ip_cidr to $MY_IP/32"
    (
      cd "$FOUNDATION_DIR"
      terraform plan -input=false -out=tfplan
      if confirm "Apply this plan (only the Jenkins port 8080 rule should change)?"; then
        terraform apply -input=false tfplan
        ok "Foundation updated"
      else
        warn "Not applied. Run later: cd foundation && terraform apply tfplan"
      fi
    )
  fi
fi

# ---------- 2. foundation outputs ----------
step "Reading foundation outputs"
OUT_JSON="$(terraform -chdir="$FOUNDATION_DIR" output -json 2>/dev/null)" \
  || die "terraform output failed. Is the foundation applied and initialised?"
[[ "$OUT_JSON" != "{}" ]] || die "Foundation has no outputs. Apply it first."

ACCOUNT_ID="$(jq -r '.account_id.value // empty' <<<"$OUT_JSON")"
AGENT_IP="$(jq -r '.agent_ip.value // empty' <<<"$OUT_JSON")"
JENKINS_URL="$(jq -r '.jenkins_url.value // empty' <<<"$OUT_JSON")"
if [[ -n "$ADMIN_NAME" ]]; then
  ADMIN_ARN="$(jq -r --arg n "$ADMIN_NAME" '.admin_user_arns.value[]? | select(endswith("/" + $n))' <<<"$OUT_JSON" | head -1)"
  [[ -n "$ADMIN_ARN" ]] || die "No admin user named '$ADMIN_NAME' in admin_user_arns"
else
  ADMIN_ARN="$(jq -r '.admin_user_arns.value[0] // empty' <<<"$OUT_JSON")"
fi

[[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || die "account_id output missing or invalid: '$ACCOUNT_ID'"
is_ipv4 "$AGENT_IP"               || die "agent_ip output missing or invalid: '$AGENT_IP'"
[[ "$ADMIN_ARN" == arn:aws:iam::*:user/* ]] || die "admin_user_arns has no admin user. Add one to 'users' in terraform.tfvars."
[[ "$ADMIN_ARN" != */your-name ]] || die "Admin user is still the template 'your-name'. Set a real name in foundation/terraform.tfvars and apply."

STATE_BUCKET="tfstate-${ACCOUNT_ID}-use2"
ok "account:  $ACCOUNT_ID"
ok "agent IP: $AGENT_IP"
ok "admin:    $ADMIN_ARN"
ok "bucket:   $STATE_BUCKET"

# ---------- 3. FinApp repo ----------
step "Updating the FinApp repo"
cd "$FINAPP_DIR"

if [[ -n "$(git status --porcelain)" ]]; then
  git status --short
  die "FinApp repo has uncommitted changes. Commit or stash them first."
fi

BRANCH="chore/sync-ips-$(date +%Y%m%d-%H%M)"
if ! $DRY_RUN; then
  git fetch origin "$BASE_BRANCH" --quiet
  git checkout -B "$BRANCH" "origin/$BASE_BRANCH" --quiet
  ok "On new branch $BRANCH (from origin/$BASE_BRANCH)"
fi

CIDRS_TF="[\"$AGENT_IP/32\", \"$MY_IP/32\"]"
CIDRS_K8S="$MY_IP/32,$AGENT_IP/32"

apply_edits() {
  local f
  for f in infra/envs/*/terraform.tfvars; do
    [[ -f "$f" ]] || continue
    edit "s|^(\\s*api_allowed_cidrs\\s*=\\s*)\\[.*\\]|\${1}$CIDRS_TF|" "$f"
    edit "s|^(\\s*admin_role_arn\\s*=\\s*)\"[^\"]*\"|\${1}\"$ADMIN_ARN\"|" "$f"
  done
  for f in infra/envs/*/backend.tf infra/global/main.tf; do
    [[ -f "$f" ]] || continue
    edit "s|^(\\s*bucket\\s*=\\s*)\"tfstate-[^\"]*\"|\${1}\"$STATE_BUCKET\"|" "$f"
  done
  for f in k8s/overlays/*/kustomization.yaml; do
    [[ -f "$f" ]] || continue
    # only the inbound-cidrs value: two /32 addresses separated by a comma
    edit "s|^(\\s*value:\\s*)[^,\\s#]+/32,[^,\\s#]+/32|\${1}$CIDRS_K8S|" "$f"
  done
}

if $DRY_RUN; then
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  git archive "origin/$BASE_BRANCH" 2>/dev/null | tar -x -C "$TMP" \
    || git archive HEAD | tar -x -C "$TMP"
  cp -R "$TMP" "$TMP.orig"
  ( cd "$TMP" && apply_edits )
  echo
  diff -ru "$TMP.orig" "$TMP" | sed "s|$TMP.orig/||; s|$TMP/||" || true
  rm -rf "$TMP.orig"
  echo
  ok "Dry run finished: nothing was changed"
  exit 0
fi

apply_edits

if git diff --quiet; then
  ok "Everything already matches. Nothing to commit."
  git checkout "$BASE_BRANCH" --quiet
  git branch -D "$BRANCH" --quiet
  exit 0
fi

echo
git --no-pager diff --stat
echo
git --no-pager diff --color=always -U0 | grep -v '^\(diff\|index\|---\|+++\)' || true

# Safety net: nothing template-like or stale may remain
if grep -rnE '<(ACCOUNT_ID|AGENT_IP|YOUR_IP|ADMIN_ROLE_ARN)>|user/your-name' infra k8s; then
  die "Placeholders are still present (listed above). Fix them before pushing."
fi

if ! confirm "Commit and push these changes as $BRANCH?"; then
  warn "Left the changes uncommitted on $BRANCH for you to review."
  exit 0
fi

git add infra k8s
git commit -m "Sync IPs, account and admin ARN from foundation outputs

agent_ip:  $AGENT_IP
your IP:   $MY_IP
admin:     $ADMIN_ARN
bucket:    $STATE_BUCKET" --quiet
git push -u origin "$BRANCH" --quiet
ok "Pushed $BRANCH"

# ---------- PR ----------
REMOTE_URL="$(git remote get-url origin)"
REPO_SLUG="$(sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##' <<<"$REMOTE_URL")"
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh pr create --base "$BASE_BRANCH" --head "$BRANCH" \
    --title "Sync IPs and admin ARN after foundation rebuild" \
    --body "Automated by finapp-foundation/scripts/sync-ips.sh. Merging into $BASE_BRANCH applies and deploys dev." \
    && ok "PR opened"
else
  ok "Open the PR here: https://github.com/$REPO_SLUG/compare/$BASE_BRANCH...$BRANCH?expand=1"
fi

git checkout "$BASE_BRANCH" --quiet

step "Done"
echo "Jenkins:       ${JENKINS_URL:-unknown}"
echo "GitHub webhook payload URL: ${JENKINS_URL%/}/github-webhook/"
warn "Merging the PR into $BASE_BRANCH runs terraform apply for dev (hourly EKS/NAT/RDS charges start)."
