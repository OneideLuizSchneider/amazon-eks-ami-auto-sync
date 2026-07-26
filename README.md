# amazon-eks-ami-git-auto-sync

Tracks [`awslabs/amazon-eks-ami`](https://github.com/awslabs/amazon-eks-ami) — the
Packer configuration AWS uses to build the EKS-optimized AMI — and opens a pull
request whenever AWS publishes a new stable AMI release.

Upstream is a **git submodule pinned to a release tag**, not a vendored copy.
This repo holds a pointer, not 53 MB of someone else's source.

## Layout

| Path | What it is |
| --- | --- |
| `amazon-eks-ami/` | Submodule → `awslabs/amazon-eks-ami`, pinned to a release commit |
| `.upstream-release.json` | The pinned release in human-readable form: tag, commit, publish date |
| `.github/workflows/upstream-sync.yml` | Daily release watcher; opens the bump PR |
| `.github/workflows/verify-pin.yml` | Asserts the pin is a real, published, non-prerelease commit |

## Working with it

Clone without the upstream tree (the default — fast, ~1 MB):

```sh
git clone https://github.com/OneideLuizSchneider/amazon-eks-ami-git-auto-sync.git
```

Materialize the upstream tree when you actually need the files. `--filter=blob:none`
fetches the full history graph but no file contents until something asks for them:

```sh
git submodule update --init --filter=blob:none
```

Check what is pinned:

```sh
jq . .upstream-release.json
git submodule status
```

Move to a specific release by hand:

```sh
gh workflow run upstream-sync.yml -f tag=v20260724
```

## How the sync works

`upstream-sync.yml` runs daily at 06:00 UTC, and on demand via
`workflow_dispatch`:

1. `gh api repos/awslabs/amazon-eks-ami/releases/latest` — GitHub returns the
   most recent release that is neither a draft nor a prerelease. The workflow
   re-asserts both flags anyway, which is what guards the manual-dispatch path.
2. `gh api repos/.../commits/<tag>` resolves the tag to a commit SHA.
3. If that SHA already equals the current gitlink, the run ends. No PR, no noise.
4. Otherwise the gitlink is rewritten in the index with
   `git update-index --add --cacheinfo 160000,<sha>,amazon-eks-ami`, and
   `.upstream-release.json` is regenerated.
5. The new pin is validated against the API, then `gh pr create` opens a PR on
   `chore/upstream-<tag>` with a link to the upstream `compare/<old>...<new>` diff.

Upstream is never cloned or downloaded, in CI or during migration — the whole
sync moves a few kilobytes of JSON. `actions/checkout` runs with
`submodules: false`, so the runner never materializes the upstream tree either.

Branch names are derived from the release tag, so a re-run for the same release
targets the same branch and will not open a second PR.

### One caveat

Pull requests opened with `GITHUB_TOKEN` do not trigger `pull_request` workflows,
so `verify-pin.yml` will not appear as a check on the automated PRs. The same
assertions run inline inside `upstream-sync.yml` before the PR is opened. To make
`verify-pin.yml` a required status check on those PRs, swap `GITHUB_TOKEN` for a
fine-grained PAT or a GitHub App installation token in the sync workflow.

## Migration

`scripts/migrate-to-submodule.sh` performs the one-time conversion from the old
vendored layout. Run it once from the repo root on a clean tree; it stages
everything on a branch and stops before pushing.
