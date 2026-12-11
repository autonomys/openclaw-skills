#!/usr/bin/env bash
# Follow up on a finished attempt of an "Install smoke test" workflow run.
#
# GitHub sometimes never gives a job a runner. The job then ends as cancelled
# with no runner, no steps, and an annotation that starts with
# LOST_RUNNER_MESSAGE. When every job that did not succeed in the attempt ended
# that way, this re-runs the failed jobs, until the run has had MAX_ATTEMPTS
# attempts. An attempt with a job that did not succeed for any other reason is
# never re-run.
#
# For a nightly (scheduled) run that is not re-run, it opens the tracking issue
# or comments on it, and says which it was: a real failure, or a runner that
# still had not arrived in the last attempt.
#
# The calling workflow holds a write token and follows up on runs that can come
# from a fork, so this only talks to the GitHub API. It must never check out or
# execute anything from the run it follows up on.
#
# Usage: install-smoke-follow-up.sh [--dry-run] <run id> <run attempt>
#   --dry-run  print the decision without re-running or reporting anything
# Needs GITHUB_REPOSITORY, and GH_TOKEN for gh.

set -euo pipefail

MAX_ATTEMPTS=3
LOST_RUNNER_MESSAGE="The job was not acquired by Runner"
ISSUE_TITLE="Nightly install smoke test is failing"

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
  shift
fi
RUN_ID="${1:-}"
ATTEMPT="${2:-}"
if [[ ! "$RUN_ID" =~ ^[0-9]+$ || ! "$ATTEMPT" =~ ^[1-9][0-9]*$ ]]; then
  echo "Usage: install-smoke-follow-up.sh [--dry-run] <run id> <run attempt>" >&2
  exit 2
fi
REPO="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gh api "repos/$REPO/actions/runs/$RUN_ID/attempts/$ATTEMPT" >"$WORK/attempt.json"
status="$(jq -r '.status' "$WORK/attempt.json")"
conclusion="$(jq -r '.conclusion' "$WORK/attempt.json")"
event="$(jq -r '.event' "$WORK/attempt.json")"
run_url="$(jq -r '.html_url' "$WORK/attempt.json")/attempts/$ATTEMPT"

if [[ "$status" != "completed" ]]; then
  echo "Attempt $ATTEMPT of run $RUN_ID has not finished (status: $status)" >&2
  exit 1
fi
echo "Attempt $ATTEMPT of run $RUN_ID ($event) ended as $conclusion: $run_url"
case "$conclusion" in
  success | skipped | neutral)
    echo "Nothing to do."
    exit 0
    ;;
esac

# Job names come from the run's own workflow file, which a fork can change, so
# keep each one on a single line wherever it is printed.
gh api --paginate "repos/$REPO/actions/runs/$RUN_ID/attempts/$ATTEMPT/jobs?per_page=100" >"$WORK/job-pages.json"
jq -s '[.[].jobs[]
  | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral")
  | {
      id,
      name: (.name | gsub("[\\r\\n]+"; " ")),
      conclusion: (.conclusion // "no conclusion"),
      never_started: (.conclusion == "cancelled" and (.runner_id // 0) == 0 and ((.steps // []) | length) == 0)
    }]' "$WORK/job-pages.json" >"$WORK/unsuccessful.json"

# A job cancelled while it was still queued looks the same as a lost one, apart
# from the annotation.
: >"$WORK/lost-ids"
never_started_ids="$(jq -r '.[] | select(.never_started) | .id' "$WORK/unsuccessful.json")"
for id in $never_started_ids; do
  gh api "repos/$REPO/check-runs/$id/annotations" >"$WORK/annotations.json"
  if jq -e --arg message "$LOST_RUNNER_MESSAGE" \
    'any(.[]; (.message // "") | startswith($message))' "$WORK/annotations.json" >/dev/null; then
    echo "$id" >>"$WORK/lost-ids"
  fi
done
jq --slurpfile lost "$WORK/lost-ids" \
  'map(.id as $id | . + {lost: any($lost[]; . == $id)})' "$WORK/unsuccessful.json" >"$WORK/jobs.json"

unsuccessful="$(jq 'length' "$WORK/jobs.json")"
lost="$(jq 'map(select(.lost)) | length' "$WORK/jobs.json")"
job_lines="$(jq -r '.[] | "- \(.name): " + (if .lost then "no runner arrived" else .conclusion end)' "$WORK/jobs.json")"
echo "Jobs that did not succeed:"
echo "${job_lines:-- none reported}"

if ((unsuccessful > 0 && lost == unsuccessful)); then
  if ((ATTEMPT < MAX_ATTEMPTS)); then
    action=rerun
    echo "None of them got a runner, so the failed jobs get attempt $((ATTEMPT + 1)) of at most $MAX_ATTEMPTS."
  else
    action=report
    reason="No runner arrived: in attempt $ATTEMPT, the last automatic one, GitHub still had not given these jobs a runner, so they never ran. Every job that got a runner passed. Re-run the failed jobs to try again."
    echo "None of them got a runner, and attempt $ATTEMPT is the last automatic one."
  fi
else
  action=report
  reason="Real failure: attempt $ATTEMPT ended as $conclusion, and a missing runner does not explain it. Nothing was re-run."
  echo "This is not only missing runners, so nothing is re-run."
fi

if [[ "$action" == report && "$event" != "schedule" ]]; then
  echo "Not a nightly run, so no tracking issue."
  exit 0
fi

if [[ "$action" == report ]]; then
  body="The nightly install smoke test failed: $run_url

$reason

${job_lines:-- no job reported a result}"
fi

if [[ "$DRY_RUN" == true ]]; then
  if [[ "$action" == rerun ]]; then
    echo "Dry run: not re-running."
  else
    echo "Dry run: not reporting. The issue \"$ISSUE_TITLE\" would get:"
    echo "$body"
  fi
  exit 0
fi

latest_attempt="$(gh api "repos/$REPO/actions/runs/$RUN_ID" | jq -r '.run_attempt')"
if [[ "$latest_attempt" != "$ATTEMPT" ]]; then
  echo "Run $RUN_ID is already on attempt $latest_attempt, so attempt $ATTEMPT is left alone."
  exit 0
fi

if [[ "$action" == rerun ]]; then
  gh run rerun "$RUN_ID" --failed --repo "$REPO"
  exit 0
fi

number="$(gh issue list --repo "$REPO" --state open --search "\"$ISSUE_TITLE\" in:title" --json number \
  | jq -r '.[0].number // empty')"
if [[ -n "$number" ]]; then
  gh issue comment "$number" --repo "$REPO" --body "$body"
else
  gh issue create --repo "$REPO" --title "$ISSUE_TITLE" --body "$body"
fi
