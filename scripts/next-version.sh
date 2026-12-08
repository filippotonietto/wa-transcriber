#!/bin/bash
# Prints the next release version, worked out from the commit subjects since the latest v* tag,
# or nothing when no release is due. PRs are squash-merged, so the subjects are the PR titles
# (Conventional Commits):
#   feat!: / fix!: / "BREAKING CHANGE" in the body  -> major
#   feat:                                            -> minor
#   fix: / perf:                                     -> patch
#   anything else (docs:, chore:, ci:, refactor:, …) -> no release
set -euo pipefail

last=$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)
range=HEAD
[[ -n "$last" ]] && range="$last..HEAD"
subjects=$(git log --format=%s "$range")
bodies=$(git log --format=%b "$range")

if grep -qE '^[a-z]+(\([^)]*\))?!:' <<<"$subjects" || grep -q '^BREAKING CHANGE' <<<"$bodies"; then
  bump=major
elif grep -qE '^feat(\([^)]*\))?:' <<<"$subjects"; then
  bump=minor
elif grep -qE '^(fix|perf)(\([^)]*\))?:' <<<"$subjects"; then
  bump=patch
else
  exit 0
fi

current=${last#v}
IFS=. read -r major minor patch <<<"${current:-0.0.0}"
case $bump in
  major) echo "$((major + 1)).0.0" ;;
  minor) echo "$major.$((minor + 1)).0" ;;
  patch) echo "$major.$minor.$((patch + 1))" ;;
esac
