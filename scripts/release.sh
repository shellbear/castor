#!/bin/sh
# Cut a release from this machine: push main and wait for CI to pass on it,
# then tag, wait for CI to publish the GitHub release, and point the Homebrew
# tap at it.
#
#   ./scripts/release.sh           # release the version in project.yml
#   ./scripts/release.sh --check   # run the preflight checks only
#
# Before running: bump MARKETING_VERSION in project.yml, give CHANGELOG.md a
# "## [X.Y.Z] - YYYY-MM-DD" section, and commit both on main.
set -eu

cd "$(dirname "$0")/.."

check_only=0
[ "${1:-}" = "--check" ] && check_only=1

version="$(sed -n 's/^ *MARKETING_VERSION: *//p' project.yml | tr -d '" ')"
tag="v$version"
fail() { echo "error: $*" >&2; exit 1; }

# --- preflight ---------------------------------------------------------------
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || fail "not on main"
[ -z "$(git status --porcelain)" ] || fail "working tree has uncommitted changes"
./scripts/release-notes.sh "$version" > /dev/null || fail "add a CHANGELOG.md section for $version first"
git fetch --quiet origin main --tags
git rev-parse -q --verify "refs/tags/$tag" > /dev/null && fail "tag $tag already exists (bump MARKETING_VERSION in project.yml?)"
[ -z "$(git rev-list HEAD..origin/main)" ] || fail "origin/main has commits you don't have; pull first"

echo "preflight ok: ready to release $tag"
[ "$check_only" -eq 1 ] && exit 0

# --- CI on main first --------------------------------------------------------
# A tag is forever; a broken build should be found before there is one. CI
# packages exactly what the Release workflow will.
head="$(git rev-parse HEAD)"
if [ "$(git rev-parse origin/main)" != "$head" ]; then
  git push --quiet origin main
  echo "pushed main; waiting for CI before tagging"
fi
ci_id=""
for _ in $(seq 1 30); do
  ci_id="$(gh run list --workflow ci.yml --commit "$head" --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
  [ -n "$ci_id" ] && break
  sleep 4
done
[ -n "$ci_id" ] || fail "CI never started for $head"
gh run watch "$ci_id" --exit-status > /dev/null || fail "CI failed on main, nothing was tagged: gh run view $ci_id --log-failed"
echo "CI passed on main"

# --- tag and push ------------------------------------------------------------
# The commit CI just passed, whatever HEAD has become in the meantime.
git tag -a "$tag" -m "castor $version" "$head"
git push --quiet origin "$tag"
echo "pushed $tag; waiting for the Release workflow"

# --- wait for the GitHub release ---------------------------------------------
run_id=""
for _ in $(seq 1 30); do
  run_id="$(gh run list --workflow release.yml --branch "$tag" --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
  [ -n "$run_id" ] && break
  sleep 4
done
[ -n "$run_id" ] || fail "the Release workflow never started for $tag"
gh run watch "$run_id" --exit-status > /dev/null || fail "Release workflow failed: gh run view $run_id --log-failed"
echo "GitHub release published: $(gh release view "$tag" --json url --jq .url)"

# --- Homebrew ----------------------------------------------------------------
./scripts/update-tap.sh "$version"
