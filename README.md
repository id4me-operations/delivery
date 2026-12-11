# delivery

Level 0 of the id4me-operations GitHub organisation: the protection every repo
here runs under, declared as code and changed only by a pull request to this
repo. The factory that drives these repos (id4me.operations.factory) explains
the organisation and its levels in `docs/id4me-operations-org.md`.

## What is here

```
rulesets/main.json            the org ruleset on every repo's default branch
rulesets/release-tags.json    v* tags cannot be moved or deleted
scripts/rulesets.sh           check (read-only) or apply the rulesets
scripts/risk-approval.sh      post id4me-operations/risk-approval on open pull requests
scripts/identity.sh           the Infisical OIDC identities, level0 and lab (plan or apply)
scripts/app-token.sh          a guard App installation token, from its id and key
scripts/ci-token.sh           the same, in a job, with the key read from Infisical by OIDC
scripts/lib.sh                shared: org, Infisical OIDC login and secret read, masking
.github/workflows/ci.yml      check: tests/run.sh on every pull request and push to main
.github/workflows/apply.yml   applies rulesets/ when main changes them
.github/workflows/drift.yml   daily: fails when GitHub differs from rulesets/
.github/workflows/risk-approval.yml   hourly and on dispatch: the risk approval status
.github/workflows/lab-deploy.yml      reusable: a repo's v* tag builds, pushes and deploys its lab app
tests/run.sh                  offline checks against fakes, run by ci.yml
```

## The rulesets

`rulesets/<name>.json` is the body of GitHub's org ruleset API. `main`:

- no deletion, no force push;
- merge or squash only, through a pull request;
- required statuses, strict, each pinned to its app (`integration_id`), so no
  other source can satisfy it:
  - `check`, the repo's own CI (GitHub Actions, 15368);
  - `id4me-reviewer/approved`, the AI reviewer's approval of the head
    (id4me-reviewer, 5485746), required on every pull request;
  - `id4me-operations/risk-approval` (the guard App, id4me-operations-level0);
- no bypass actors, so an org owner is held to it too.

`release-tags` refuses moving or deleting a `v*` tag, so a released tag
always names the commit that was deployed.

```
scripts/rulesets.sh check   # read-only; one line per difference, exit 1
scripts/rulesets.sh apply   # only from this repo's main in Actions, or a typed confirmation on a terminal
```

`apply.yml` runs apply when a merge to main changes `rulesets/`, as the
guard App, and then checks. `drift.yml` checks daily. Changing a ruleset is a
pull request here; nothing else changes it.

## The risk approval

riskelle scores every open pull request's head (the rules come from its base
branch). Low is success. High or Medium is success only when a member of the
org's `approvers` team, other than the pull request's author, has approved
that exact head; a later push or a later request for changes withdraws it.
The status is posted as the guard App, from a job that runs only on this
repo's main, so a pull request elsewhere cannot post it for itself.

`risk-approval.yml` runs hourly over every open pull request, and on
dispatch for one:

```
gh workflow run risk-approval.yml -R id4me-operations/delivery -f repo=<repo> -f pr=<n>
```

## The guard App and its key

id4me-operations-level0 is a GitHub App owned by the organisation: commit
statuses write, contents and pull requests read, organization administration
write (rulesets) and members read (the approvers team). Its id and private key
are `LEVEL0_APP_ID` and `LEVEL0_APP_KEY` in Infisical project
id4me-operations-level0, Production. The only identity that reads them,
id4me-operations-level0-ci, logs in with a GitHub OIDC token bound to this
repo's main (`scripts/identity.sh apply level0`). No person or agent holds
an installation token of it.

## Lab deploys

A lab app repo's release workflow calls the reusable deploy on its `v*`
tags:

```yaml
on:
  push:
    tags: ['v*']
jobs:
  deploy:
    permissions:
      contents: read
      id-token: write
    uses: id4me-operations/delivery/.github/workflows/lab-deploy.yml@main
    with:
      app: <lab app>
```

It refuses a tag whose commit is not on main, builds the image before it
holds any token, reads the app's lab deploy token from Infisical project
lab-deploy-tokens, Production, `/<repo>` (the calling repository's name),
pushes the image to the lab registry and runs `lab deploy`.

One Infisical identity, id4me-operations-lab-deploy (`scripts/identity.sh
apply lab`), serves every lab app. It accepts only a GitHub OIDC token of a
tag run of an id4me-operations repository whose job is this workflow on this
repo's main (`repository_owner`, `ref_type` and `job_workflow_ref`
claims). Infisical's free plan has no path-scoped grants, so the identity may
read the whole project; what a run reads is fixed by this workflow, which
reads only its own repository's folder and which no other repo can change. A
new lab app needs only its token in `/<repo>`.

## Tests

```
tests/run.sh
```

Offline, no credentials: every script is valid, executable and
shellcheck-clean; no file carries a comment; the rulesets keep their
invariants (no bypass, every required status pinned, the three statuses
required); the workflows run on GitHub-hosted runners and only from main; and
`rulesets.sh` and `risk-approval.sh` run against a fake `gh`.
