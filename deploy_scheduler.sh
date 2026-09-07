#!/usr/bin/env bash
#
# Reliable scheduling via Google Cloud Scheduler.
#
# GitHub's own cron is unreliable for private/new repos, so instead a Cloud
# Scheduler job POSTs to GitHub's API every 30 minutes to trigger the SAME
# "Sync Gradescope to Google Calendar" workflow. All sync code stays on
# GitHub Actions; this is just a dependable clock.
#
# Prerequisites:
#   • gcloud CLI installed and logged in     (https://cloud.google.com/sdk)
#   • a GitHub fine-grained token (see below)
#
# Run:  bash deploy_scheduler.sh
#
set -euo pipefail

REPO="cytocracy/Gradescope"
WORKFLOW="sync.yml"
BRANCH="main"
JOB_NAME="gradescope-sync"
SCHEDULE="*/30 * * * *"          # every 30 min; Cloud Scheduler fires on time
DEFAULT_LOCATION="us-central1"

bold() { printf "\033[1m%s\033[0m\n" "$1"; }
ok()   { printf "\033[32m✓ %s\033[0m\n" "$1"; }
err()  { printf "\033[31m✗ %s\033[0m\n" "$1"; }
step() { printf "\n\033[1;36m── %s ─────────────────────────────\033[0m\n" "$1"; }

bold "Cloud Scheduler → GitHub Actions (reliable Gradescope sync clock)"

# ── 0. gcloud ready? ─────────────────────────────────────────────────────
step "Step 0 · Check gcloud"
if ! command -v gcloud >/dev/null 2>&1; then
  err "gcloud not found. Install the Google Cloud SDK, then re-run:"
  echo "   https://cloud.google.com/sdk/docs/install"
  exit 1
fi
ACCOUNT="$(gcloud config get-value account 2>/dev/null || true)"
if [ -z "$ACCOUNT" ] || [ "$ACCOUNT" = "(unset)" ]; then
  err "Not logged in. Run:  gcloud auth login"; exit 1
fi
PROJECT="$(gcloud config get-value project 2>/dev/null || true)"
if [ -z "$PROJECT" ] || [ "$PROJECT" = "(unset)" ]; then
  read -r -p "   Google Cloud project id: " PROJECT
  gcloud config set project "$PROJECT" >/dev/null
fi
ok "Account: $ACCOUNT   Project: $PROJECT"

read -r -p "   Region for the scheduler job [$DEFAULT_LOCATION]: " LOCATION
LOCATION="${LOCATION:-$DEFAULT_LOCATION}"

# ── 1. GitHub token ──────────────────────────────────────────────────────
step "Step 1 · GitHub token"
cat <<EOG
   Create a fine-grained token so Cloud Scheduler can trigger the workflow:
     1. https://github.com/settings/tokens?type=beta  → Generate new token
     2. Repository access → Only select repositories → $REPO
     3. Permissions → Repository → Actions → Read and write
     4. (Optional) set an expiry; you'll re-run this script to rotate it.
     5. Generate and copy the token (starts with github_pat_…).
EOG
read -r -s -p "   Paste the GitHub token (hidden): " GH_TOKEN; echo
if [ -z "$GH_TOKEN" ]; then err "No token entered."; exit 1; fi

echo "   Verifying the token can trigger the workflow…"
HTTP=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer $GH_TOKEN" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  "https://api.github.com/repos/$REPO/actions/workflows/$WORKFLOW/dispatches" \
  -d "{\"ref\":\"$BRANCH\"}")
if [ "$HTTP" = "204" ]; then
  ok "Token works — a test run was just dispatched (check the Actions tab)."
else
  err "GitHub returned HTTP $HTTP. Check the token's repo + Actions:write permission."
  exit 1
fi

# ── 2. Enable API ────────────────────────────────────────────────────────
step "Step 2 · Enable Cloud Scheduler API"
gcloud services enable cloudscheduler.googleapis.com --project "$PROJECT" >/dev/null
ok "cloudscheduler.googleapis.com enabled."

# ── 3. Create / update the job ───────────────────────────────────────────
step "Step 3 · Create the scheduler job"
URI="https://api.github.com/repos/$REPO/actions/workflows/$WORKFLOW/dispatches"
HEADERS="Accept=application/vnd.github+json,X-GitHub-Api-Version=2022-11-28,User-Agent=cloud-scheduler,Authorization=Bearer $GH_TOKEN"
BODY="{\"ref\":\"$BRANCH\"}"

if gcloud scheduler jobs describe "$JOB_NAME" --location "$LOCATION" --project "$PROJECT" >/dev/null 2>&1; then
  ACTION=update
else
  ACTION=create
fi
gcloud scheduler jobs "$ACTION" http "$JOB_NAME" \
  --project "$PROJECT" \
  --location "$LOCATION" \
  --schedule "$SCHEDULE" \
  --time-zone "Etc/UTC" \
  --uri "$URI" \
  --http-method POST \
  --headers "$HEADERS" \
  --message-body "$BODY" \
  --attempt-deadline 60s >/dev/null
ok "Scheduler job '$JOB_NAME' ${ACTION}d in $LOCATION (runs: $SCHEDULE UTC)."

# ── 4. Kick it once to confirm end-to-end ────────────────────────────────
step "Step 4 · Test run"
gcloud scheduler jobs run "$JOB_NAME" --location "$LOCATION" --project "$PROJECT" >/dev/null
ok "Triggered the job now. Verify in GitHub → Actions that a run appears."

step "Done"
ok "Reliable scheduling is live."
echo "  • It runs every 30 min in the cloud (laptop can be closed)."
echo "  • Pause:   gcloud scheduler jobs pause  $JOB_NAME --location $LOCATION"
echo "  • Resume:  gcloud scheduler jobs resume $JOB_NAME --location $LOCATION"
echo "  • Rotate the GitHub token by re-running this script."
echo ""
echo "  You can now leave GitHub's own cron in place or remove the 'schedule:'"
echo "  block from .github/workflows/sync.yml — Cloud Scheduler is the real clock."
