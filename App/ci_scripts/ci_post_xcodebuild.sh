#!/bin/zsh
# Xcode Cloud post-build hook: an App-Store-signed build gets the last commit subjects as
# TestFlight's "What to Test", so a tester sees what moved.
set -e

if [ -z "$CI_APP_STORE_SIGNED_APP_PATH" ]; then
  echo "Not an App Store signed build — skipping TestFlight notes."
  exit 0
fi

if [ -n "$CI_PRIMARY_REPOSITORY_PATH" ]; then
  REPO_ROOT="$CI_PRIMARY_REPOSITORY_PATH"
else
  REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fi

# Xcode Cloud reads the notes only from a TestFlight folder next to the .xcodeproj.
TESTFLIGHT_DIR="$REPO_ROOT/App/TestFlight"
mkdir -p "$TESTFLIGHT_DIR"

# Xcode Cloud clones shallow, so without this the notes hold a single commit.
if [ "$(git -C "$REPO_ROOT" rev-parse --is-shallow-repository)" = "true" ]; then
  # Not worth failing an already-signed build over: keep the history that is already here.
  git -C "$REPO_ROOT" fetch --deepen 10 || echo "Could not deepen the clone — notes will be shorter."
fi

git -C "$REPO_ROOT" log -10 --pretty=format:"- %s" > "$TESTFLIGHT_DIR/WhatToTest.en-US.txt"
echo "Wrote $TESTFLIGHT_DIR/WhatToTest.en-US.txt"
