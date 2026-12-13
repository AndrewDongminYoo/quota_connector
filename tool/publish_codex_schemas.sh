#!/usr/bin/env bash
set -euo pipefail

fixtures=tool/fixtures/codex_app_server
candidate="$RUNNER_TEMP/candidate"
branch=automation/codex-schema-refresh
remote_ref="refs/heads/$branch"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
test "$(cat "$candidate/version.txt")" = "$VERSION"

gh auth setup-git
git fetch origin "$BASE_BRANCH"
if [ "$(git rev-parse HEAD)" != "$(git rev-parse FETCH_HEAD)" ]; then
  echo "The default branch advanced during schema generation. Rerun the workflow." >&2
  exit 1
fi

# Copy only the expected payload. The publish job never runs generated content.
for mode in stable experimental; do
  for schema in GetAccountRateLimitsResponse GetAccountResponse; do
    source="$candidate/$mode/$schema.json"
    test -f "$source" && test ! -L "$source"
    jq -e --arg title "$schema" 'type == "object" and .title == $title' "$source" >/dev/null
    cp "$source" "$fixtures/$mode/$schema.json"
  done
done
if git diff --quiet -- "$fixtures/stable" "$fixtures/experimental"; then
  exit 0
fi
printf '%s\n' "$VERSION" > "$fixtures/version.txt"

existing=$(git ls-remote --refs origin "$remote_ref" | cut -f1)
if [ -n "$existing" ]; then
  git fetch origin "$remote_ref"
  test "$(git rev-parse FETCH_HEAD)" = "$existing"
fi

if [ "$COMPATIBILITY" = success ]; then
  status='The consumed fields passed the compatibility tests.'
else
  status='Compatibility tests failed. Resolve incompatibilities before merging.'
fi
title="chore: refresh Codex schemas for $VERSION"
body="$RUNNER_TEMP/codex-pr-body.md"
printf '%s\n\n%s\n\n%s\n' \
  "Refresh the generated stable and experimental account schemas for Codex $VERSION." \
  "$status" \
  "See the [schema refresh run]($GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID) for the compatibility results." > "$body"

review=$(gh pr list --head "$branch" --base "$BASE_BRANCH" --state open \
  --json isCrossRepository,number --jq '.[] | select(.isCrossRepository == false) | .number')

if [ -n "$existing" ] && git diff --quiet "$existing" -- "$fixtures"; then
  # If publication stopped after a successful push, finish opening the review.
  if [ -n "$review" ]; then
    exit 0
  fi
  previous=$(gh pr list --head "$branch" --base "$BASE_BRANCH" --state closed \
    --json headRefOid,isCrossRepository --jq '.[] | select(.isCrossRepository == false) | .headRefOid')
  if grep -Fxq "$existing" <<< "$previous"; then
    exit 0
  fi
else
  if [ -n "$existing" ]; then
    # This branch belongs to the workflow. Refuse to overwrite operator commits.
    git log --format='%ae' "HEAD..$existing" > "$RUNNER_TEMP/codex-branch-authors.txt"
    if grep -qvxF '41898282+github-actions[bot]@users.noreply.github.com' "$RUNNER_TEMP/codex-branch-authors.txt"; then
      echo "The schema review branch contains commits from another author" >&2
      exit 1
    fi
  fi
  git add -- "$fixtures"
  git -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -m "$title"
  git push --force-with-lease="$remote_ref:$existing" origin "HEAD:$remote_ref"
fi

if [ -n "$review" ]; then
  gh pr edit "$review" --title "$title" --body-file "$body"
else
  gh pr create --head "$branch" --base "$BASE_BRANCH" --title "$title" --body-file "$body"
fi
