#!/bin/bash
set -euo pipefail

fail() { echo "Release source verification failed: $1" >&2; exit 1; }

verify_packaging_commit() {
  local packaging=$1
  [[ $packaging =~ ^[a-f0-9]{40}$ ]] || fail "Expected a full packaging commit SHA."
  git merge-base --is-ancestor "$packaging" refs/remotes/origin/master ||
    fail "Packaging commit is outside origin/master."
  git merge-base --is-ancestor "$SOURCE_COMMIT" "$packaging" ||
    fail "Tagged source is not an ancestor of the packaging commit."
  git diff --no-ext-diff --no-renames --quiet "$SOURCE_COMMIT" "$packaging" -- . \
    ':(exclude,literal).github/workflows/release-gate.yml' \
    ':(exclude,literal)Documentation/Release.md' \
    ':(exclude,literal)Scripts/package-release.sh' \
    ':(exclude,literal)Scripts/release-assets.sh' \
    ':(exclude,literal)Scripts/verify-release-source.sh' ||
    fail "The packaging commit differs from the tagged source outside the release files."
}

[[ ${GITHUB_ACTIONS:-} == true &&
   ${GITHUB_REPOSITORY:-} == agents-tools/app &&
   ${GITHUB_EVENT_NAME:-} == workflow_dispatch &&
   ${GITHUB_REF:-} == refs/heads/master ]] || fail "Dispatch from agents-tools/app master."
[[ ${RELEASE_TAG:-} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Expected a version tag."
[[ ${SOURCE_COMMIT:-} =~ ^[a-f0-9]{40}$ &&
   ${GITHUB_SHA:-} == "$(git rev-parse HEAD)" ]] || fail "Expected full commit SHAs."
git merge-base --is-ancestor "$GITHUB_SHA" refs/remotes/origin/master ||
  fail "Dispatch commit is outside origin/master."
git merge-base --is-ancestor "$SOURCE_COMMIT" refs/remotes/origin/master ||
  fail "Source is outside origin/master."

# Resolve the tag from the remote again so a deleted or moved tag fails.
git fetch --quiet --no-tags origin "refs/tags/$RELEASE_TAG"
[[ $(git rev-parse 'FETCH_HEAD^{commit}') == "$SOURCE_COMMIT" ]] || fail "Tag points to another commit."
[[ $(git rev-parse FETCH_HEAD) == "$(git rev-parse "refs/tags/$RELEASE_TAG")" ]] ||
  fail "Tag object changed after checkout."

case ${OPERATION:-publish} in
  publish) verify_packaging_commit "$GITHUB_SHA" ;;
  verify-public) ;;
  *) fail "Expected publish or verify-public." ;;
esac

# Restored candidates carry the packaging revision from their original run.
if [[ $# == 1 ]]; then
  verify_packaging_commit "$1"
elif [[ $# != 0 ]]; then
  fail "Expected at most one original packaging commit."
fi
