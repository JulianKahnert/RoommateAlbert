#!/usr/bin/env bash
# Prints a Before/After markdown table of changed snapshot reference images (base vs HEAD).
# HEAD must be pushed, otherwise the image links don't resolve.
set -euo pipefail
BASE_REF="${1:-$(gh pr view --json baseRefName -q .baseRefName 2>/dev/null \
  || git symbolic-ref --short refs/remotes/origin/HEAD | sed 's@^origin/@@')}"
git fetch -q origin "$BASE_REF"
BASE=$(git merge-base "origin/$BASE_REF" HEAD)
HEAD_SHA=$(git rev-parse HEAD)
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)
img() { echo "<img src=\"https://github.com/$REPO/blob/$1/$2?raw=true\" width=\"250\">"; }
rows=$(git diff --name-status --no-renames "$BASE" HEAD -- '*__Snapshots__*' | grep -E '\.png$' || true)
[ -z "$rows" ] && { echo "_No snapshot changes._"; exit 0; }
echo "| Snapshot | Before | After |"
echo "|---|---|---|"
while IFS=$'\t' read -r st path; do
  name=$(basename "$path" .png)
  case "$st" in
    A) echo "| \`$name\` | _new_ | $(img "$HEAD_SHA" "$path") |" ;;
    D) echo "| \`$name\` | $(img "$BASE" "$path") | _deleted_ |" ;;
    *) echo "| \`$name\` | $(img "$BASE" "$path") | $(img "$HEAD_SHA" "$path") |" ;;
  esac
done <<< "$rows"
