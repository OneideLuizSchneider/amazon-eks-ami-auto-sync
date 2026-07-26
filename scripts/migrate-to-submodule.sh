#!/usr/bin/env bash
#
# One-time migration: replace the vendored copy of awslabs/amazon-eks-ami with a
# git submodule pinned to the latest stable upstream release.
#
# Run once, from the repository root, on a clean working tree:
#
#     ./scripts/migrate-to-submodule.sh              # latest stable release
#     ./scripts/migrate-to-submodule.sh v20260724    # a specific release tag
#
# The script stages everything on a new branch and stops before pushing, so you
# can inspect the result. Nothing is fetched from upstream: the release commit
# comes from the GitHub API and the gitlink is written straight into the index.

set -euo pipefail

UPSTREAM_REPO="awslabs/amazon-eks-ami"
UPSTREAM_URL="https://github.com/${UPSTREAM_REPO}.git"
SUBMODULE_PATH="amazon-eks-ami"
STATE_FILE=".upstream-release.json"
BRANCH="chore/vendored-tree-to-submodule"

die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }
info() { printf '\033[36m==>\033[0m %s\n' "$*"; }

# --- preflight ---------------------------------------------------------------

command -v gh >/dev/null || die "gh (GitHub CLI) is required: https://cli.github.com"
command -v jq >/dev/null || die "jq is required"
gh auth status >/dev/null 2>&1 || die "gh is not authenticated - run: gh auth login"

git rev-parse --show-toplevel >/dev/null 2>&1 || die "not inside a git repository"
[[ "$(git rev-parse --show-toplevel)" == "$PWD" ]] || die "run this from the repository root"
# The tooling this migration introduces is expected to be uncommitted when the
# script runs - it has to land in the same commit as the submodule swap. If
# upstream-sync.yml reached the default branch first, its daily cron would fire
# against a repo with no .gitmodules and write a gitlink over the vendored tree.
# Anything *else* dirty is the user's work, and we refuse to bury it.
TOOLING_RE="^(README\.md|scripts/migrate-to-submodule\.sh|\.github/workflows/(upstream-sync|verify-pin)\.yml)$"
unexpected="$(
  git status --porcelain --untracked-files=all \
    | sed 's/^...//' \
    | { grep -Ev "${TOOLING_RE}" || true; }
)"
if [[ -n "${unexpected}" ]]; then
  die "working tree has unrelated changes - commit or stash them first:
$(sed 's/^/    /' <<<"${unexpected}")"
fi

[[ -d "${SUBMODULE_PATH}" ]] || die "${SUBMODULE_PATH}/ not found - already migrated?"
[[ ! -f .gitmodules ]] || die ".gitmodules already exists - already migrated?"

for wf in .github/workflows/upstream-sync.yml .github/workflows/verify-pin.yml; do
  [[ -f "${wf}" ]] || die "${wf} is missing - copy both workflow files into .github/workflows/ first"
done

# --- resolve the target release ----------------------------------------------

if [[ $# -gt 0 ]]; then
  endpoint="repos/${UPSTREAM_REPO}/releases/tags/$1"
else
  endpoint="repos/${UPSTREAM_REPO}/releases/latest"
fi

info "Resolving upstream release via the GitHub API"
release="$(gh api "${endpoint}")"

TAG="$(jq -er '.tag_name'     <<<"${release}")"
DRAFT="$(jq -r '.draft'      <<<"${release}")"
PRERELEASE="$(jq -r '.prerelease' <<<"${release}")"
PUBLISHED="$(jq -er '.published_at' <<<"${release}")"
RELEASE_URL="$(jq -er '.html_url'   <<<"${release}")"

[[ "${DRAFT}" == "false" ]]      || die "${TAG} is a draft release"
[[ "${PRERELEASE}" == "false" ]] || die "${TAG} is a prerelease"

SHA="$(gh api "repos/${UPSTREAM_REPO}/commits/${TAG}" --jq '.sha')"
info "Target: ${TAG} (${SHA})"

# --- migrate ------------------------------------------------------------------

vendored_files="$(git ls-files "${SUBMODULE_PATH}" | wc -l | tr -d ' ')"
info "Creating branch ${BRANCH}"
git switch --create "${BRANCH}"

info "Removing ${vendored_files} vendored files from the index and working tree"
git rm -r --quiet --cached "${SUBMODULE_PATH}"
rm -rf "${SUBMODULE_PATH:?}"

info "Writing .gitmodules"
cat >.gitmodules <<EOF
[submodule "${SUBMODULE_PATH}"]
	path = ${SUBMODULE_PATH}
	url = ${UPSTREAM_URL}
EOF

info "Writing gitlink at ${SUBMODULE_PATH} -> ${SHA}"
# Mode 160000 is a submodule entry. This is what `git submodule add` ends up
# recording; doing it by hand avoids cloning ~53 MB just to throw it away.
git update-index --add --cacheinfo "160000,${SHA},${SUBMODULE_PATH}"

info "Writing ${STATE_FILE}"
jq -n \
  --arg repository  "${UPSTREAM_REPO}" \
  --arg tag         "${TAG}" \
  --arg commit      "${SHA}" \
  --arg published   "${PUBLISHED}" \
  --arg release_url "${RELEASE_URL}" \
  '{
     repository:   $repository,
     tag:          $tag,
     commit:       $commit,
     published_at: $published,
     release_url:  $release_url
   }' >"${STATE_FILE}"

# The old workflow is superseded by upstream-sync.yml.
if [[ -f .github/workflows/ci.yml ]]; then
  info "Removing the superseded .github/workflows/ci.yml"
  git rm -q .github/workflows/ci.yml
fi

git add .gitmodules "${STATE_FILE}"
for f in \
  .github/workflows/upstream-sync.yml \
  .github/workflows/verify-pin.yml \
  scripts/migrate-to-submodule.sh \
  README.md
do
  if [[ -e "${f}" ]]; then git add "${f}"; fi
done

git commit \
  --message "refactor: track amazon-eks-ami as a submodule pinned to ${TAG}" \
  --message "Replaces the ${vendored_files}-file vendored copy of ${UPSTREAM_REPO} with a
submodule gitlink. Upstream is now pinned to a specific published release
instead of tracking main, and sync PRs are a one-line pointer change rather
than a whole-tree diff." \
  --message "Release: ${RELEASE_URL}"

cat <<EOF

$(info "Done.")

  branch    ${BRANCH}
  pinned    ${UPSTREAM_REPO}@${TAG} (${SHA})
  removed   ${vendored_files} vendored files

Inspect it:

  git show --stat
  git submodule status

Fetch the upstream tree locally when you actually need the files:

  git submodule update --init --filter=blob:none

Then push and open a PR:

  git push --set-upstream origin ${BRANCH}
  gh pr create --fill

EOF
