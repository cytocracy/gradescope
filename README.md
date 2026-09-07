# Gradescope → Google Calendar sync

Automatically mirrors your Gradescope assignments into a Google Calendar and
keeps them in sync: deadlines move when Gradescope changes them, and each
event's **title flips from `⬜ … (Due)` to `✅ … (Submitted)`** once you submit.

Runs itself every 30 minutes on GitHub Actions — no browser tab required.

## How it works

1. `gradescope.py` logs in with your email + password and scrapes every
   course → assignment (name, due date, submission status).
2. `calendar_sync.py` upserts each assignment as a calendar event, tagged with
   a private `gradescope_id`. It looks events up by that tag, so re-runs never
   create duplicates — they update the same event in place.
3. `.github/workflows/sync.yml` runs `sync.py` on a cron schedule.

## Quick start (guided)

Run the wizard — it creates the virtualenv, collects your credentials,
**verifies each one live** (logs into Gradescope, writes+deletes a test
calendar event), saves a local `.env`, and optionally pushes the GitHub
secrets:

```bash
bash setup.sh
```

Prefer to do it by hand? Follow the steps below.

## One-time setup

You do these once; after that it's fully automatic.

### 1. Create a Google service account + calendar

1. Go to <https://console.cloud.google.com/> → create (or pick) a project.
2. **APIs & Services → Library → Google Calendar API → Enable.**
3. **APIs & Services → Credentials → Create credentials → Service account.**
   Give it a name, create it, then open it → **Keys → Add key → JSON**.
   Download the JSON file. This is `GOOGLE_SERVICE_ACCOUNT_JSON`.
4. In **Google Calendar** (calendar.google.com), create a new calendar,
   e.g. "Gradescope".
5. Open that calendar's **Settings → Share with specific people →** add the
   service account's email (the `client_email` in the JSON), with permission
   **"Make changes to events."**
6. On the same settings page, copy the **Calendar ID** (looks like
   `...@group.calendar.google.com`). This is `CALENDAR_ID`.

> Why a service account? It writes to the shared calendar headlessly forever —
> no OAuth pop-ups and no token to refresh in CI.

### 2. Add GitHub secrets

Push this repo to GitHub, then **Settings → Secrets and variables → Actions →
New repository secret** for each:

| Secret | Value |
| --- | --- |
| `GRADESCOPE_EMAIL` | your Gradescope login email |
| `GRADESCOPE_PASSWORD` | your Gradescope password |
| `CALENDAR_ID` | the calendar id from step 1.6 |
| `GOOGLE_SERVICE_ACCOUNT_JSON` | paste the **entire** JSON key file contents |

### 3. Turn it on

- **Actions** tab → enable workflows → open **Sync Gradescope to Google
  Calendar** → **Run workflow** to trigger the first run manually.
- After that it runs every 30 minutes. If a run fails (e.g. Gradescope logs you
  out), GitHub emails you and it retries next cycle.

## Test locally first

Fastest: `bash setup.sh` does this for you. Manually:

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env          # fill in your values

python test_local.py          # dry run: prints what WOULD sync, writes nothing
python check_calendar.py      # verifies Google Calendar access (test event)
python sync.py                # the real thing
```

`test_local.py` hits only Gradescope, so it's safe to run repeatedly. Add
`--include-inactive` to also list past-term courses (not synced by default).

## Reliable scheduling (recommended)

GitHub's built-in `schedule:` cron is unreliable for private/new repos — runs
are frequently delayed for hours or dropped. The fix is to drive the workflow
from a dependable external clock that POSTs to GitHub's API to run this same
workflow every 30 minutes.

**First, a GitHub token** (every option needs it): create a fine-grained token
at <https://github.com/settings/tokens?type=beta> → repository access = only
`cytocracy/Gradescope` → Permissions → Repository → **Actions: Read and write**.
Copy the `github_pat_…` value.

The request every clock makes is identical:

- **Method:** `POST`
- **URL:** `https://api.github.com/repos/cytocracy/Gradescope/actions/workflows/sync.yml/dispatches`
- **Body:** `{"ref":"main"}`
- **Headers:**
  - `Accept: application/vnd.github+json`
  - `X-GitHub-Api-Version: 2022-11-28`
  - `Authorization: Bearer github_pat_…`

A successful trigger returns HTTP `204`, and a run appears under the repo's
**Actions** tab within seconds.

### Option A — cron-job.org (free, no credit card) ✅ recommended

1. Sign up at <https://cron-job.org> (email only) → **Create cronjob**.
2. Set the URL above, schedule every 30 minutes.
3. Under **Advanced / Request settings**, set method `POST`, the body, and the
   three headers above.
4. Save → **Test run** to confirm.

Note: the token is stored on cron-job.org. It's scoped to only trigger Actions
on this one repo, so the blast radius is small.

### Option B — Cloudflare Workers cron (free, no card, token stays in your account)

More private (token lives as a Worker secret you control). Create a Worker with
a `*/30 * * * *` cron trigger whose `scheduled()` handler `fetch()`es the URL
above with the headers; store the token via `wrangler secret put GH_TOKEN`.

### Option C — Google Cloud Scheduler (needs billing enabled — avoid if unwanted)

Reliable, but Google requires a billing account (a card) on the project even
though the tier is free. If that's fine, `bash deploy_scheduler.sh` sets it up.
Otherwise use Option A.

### Option D — your Mac (launchd)

Free and simple, but only runs while the Mac is awake (no overnight/closed-lid
syncs). Load a launchd plist that runs `python sync.py` in this repo every 30
min with the `.env` from `setup.sh`.

## Adjusting the scraper

Gradescope has no public API, so the parser relies on the site's HTML.
If courses or assignments come back empty, the CSS selectors in
`get_courses` / `get_assignments` (in `gradescope.py`) need a tweak — paste your
assignments-page HTML and update the selectors there.

## Notes / limits

- **Email + password only.** School SSO (Shibboleth/Duo) logins won't work with
  this scripted login.
- Events are placed as a 30-minute block ending at the deadline, with popup
  reminders 1 day and 1 hour before.
- Assignments with no due date are skipped (nothing to schedule).
- Deleting an assignment in Gradescope does **not** remove its calendar event
  (kept intentionally simple); delete stale events by hand if needed.
