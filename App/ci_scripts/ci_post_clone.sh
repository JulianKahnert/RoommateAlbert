#!/bin/zsh
# Xcode Cloud builds only with package macros it was told to trust: without this, build 77
# (2026-09-28) failed on the TCA, Dependencies and StructuredQueries macros. Locally the same
# trust comes from Xcode's prompt or `-skipMacroValidation`.
set -e

# Xcode Cloud sets CI_PRIMARY_REPOSITORY_PATH; elsewhere App/ci_scripts → ../.. is the repo root.
if [ -n "$CI_PRIMARY_REPOSITORY_PATH" ]; then
  REPO_ROOT="$CI_PRIMARY_REPOSITORY_PATH"
else
  REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
fi

# The kit's file is the one the app project resolves (see CLAUDE.md), so its revisions are
# exactly the fingerprints macro validation checks against.
PACKAGE_RESOLVED="$REPO_ROOT/RoommateAlbertKit/Package.resolved"

# One "packageIdentity targetName" pair per macro target in the resolved packages. The symptom
# of a missing line is a build error naming the macro.
PACKAGES="
swift-case-paths CasePathsMacros
swift-composable-architecture ComposableArchitectureMacros
swift-dependencies DependenciesMacrosPlugin
swift-navigation SwiftNavigationMacros
swift-perception PerceptionMacros
swift-structured-queries StructuredQueriesMacros
swift-structured-queries StructuredQueriesSQLiteMacros
"

# Collected in a file, not piped into jq: a pipe runs the loop in a subshell, where `exit 1`
# on a missing fingerprint would still let the script write a truncated macros.json.
ENTRIES="$(mktemp)"
trap 'rm -f "$ENTRIES"' EXIT

while read -r pkg target; do
  [ -z "$pkg" ] && continue

  fingerprint=$(jq -r --arg pkg "$pkg" \
    '.pins[] | select(.identity == $pkg) | .state.revision' \
    "$PACKAGE_RESOLVED")

  if [ -z "$fingerprint" ] || [ "$fingerprint" = "null" ]; then
    echo "Error: Could not find fingerprint for package '$pkg' in $PACKAGE_RESOLVED" >&2
    exit 1
  fi

  jq -n \
    --arg fp "$fingerprint" \
    --arg pkg "$pkg" \
    --arg target "$target" \
    '{fingerprint: $fp, packageIdentity: $pkg, targetName: $target}' >> "$ENTRIES"
done <<EOF
$PACKAGES
EOF

mkdir -p ~/Library/org.swift.swiftpm/security/
jq -s '.' "$ENTRIES" > ~/Library/org.swift.swiftpm/security/macros.json
