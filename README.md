# delivery

The id4me-operations GitHub organisation's protection: the rules every repo
here runs under, declared as code and changed only by a pull request to this
repo. The factory that drives these repos (id4me.operations.factory) explains
the organisation in `docs/id4me-operations-org.md`.

## What is here

```
rulesets/main.json            the org ruleset on every repo's default branch
rulesets/release-tags.json    v* tags cannot be moved or deleted
scripts/rulesets.sh           check (read-only) or apply the rulesets, from a person's terminal
scripts/identity.sh           the Infisical OIDC identity of the lab deploy (plan or apply)
scripts/lib.sh                shared: the org and the gh command
.github/workflows/ci.yml      check: tests/run.sh on every pull request and push to main
.github/workflows/lab-deploy.yml   reusable: a push to a repo's main builds, pushes and deploys its lab app
tests/run.sh                  offline checks against a fake gh, run by ci.yml
```

## The rulesets

`rulesets/<name>.json` is the body of GitHub's org ruleset API. `main`:

- no deletion, no force push;
- merge or squash only, through a pull request;
- required statuses, strict, each pinned to its app (`integration_id`), so no
  other source can satisfy it:
  - `check`, the repo's own CI (GitHub Actions, 15368);
  - `id4me-reviewer/approved`, the AI reviewer's approval of the head
    (id4me-reviewer, 5485746). Every repo here is internal, so it is the only
    approval required;
- no bypass actors, so an org owner is held to it too.

`release-tags` refuses moving or deleting a `v*` tag.

No App and no workflow sets these rules: an App takes part in the pipeline and
never sets its requirements. An org admin applies them with their own login,
from a terminal, after the pull request that changes them merges:

```
gh auth refresh -h github.com -s admin:org
scripts/rulesets.sh check   # read-only; one line per difference, exit 1
scripts/rulesets.sh apply   # refused in a workflow; asks for the org's name typed back
```

`check` is the drift check; the factory's doctor runs the same comparison
read-only. A job's own token cannot read the org's rulesets, so no scheduled
job here checks them.

## Lab deploys

A lab app repo deploys on a push to its main, that is, the merge of an
approved pull request:

```yaml
on:
  push:
    branches: [main]
jobs:
  deploy:
    permissions:
      contents: read
      id-token: write
    uses: id4me-operations/delivery/.github/workflows/lab-deploy.yml@main
    with:
      app: <lab app>
```

It refuses any run that is not a push to main, builds the image before it
holds any token, reads the app's lab deploy token from Infisical project
lab-deploy-tokens, Production, `/<repo>` (the calling repository's name),
pushes the image to the lab registry tagged with the commit and runs
`lab deploy`. Tags do not deploy: an agent can create a tag, so a tag
deploy could ship a commit nobody approved, while a commit reaches main only
through the ruleset.

One Infisical identity, id4me-operations-lab-deploy (`scripts/identity.sh
apply`), serves every lab app. It accepts only a GitHub OIDC token of a push
to main of an id4me-operations repository whose job is this workflow on this
repo's main (`repository_owner`, `event_name`, `ref`, `ref_type` and
`job_workflow_ref` claims). Infisical's free plan has no path-scoped grants,
so the identity may read the whole project; what a run reads is fixed by this
workflow, which reads only its own repository's folder and which no other repo
can change. A new lab app needs only its token in `/<repo>`.

## Tests

```
tests/run.sh
```

Offline, no credentials: every script is valid, executable and
shellcheck-clean; no file carries a comment; the rulesets keep their
invariants (no bypass, both statuses required and pinned); no workflow applies
a ruleset or holds an App key; the workflows run on GitHub-hosted runners; the
lab deploy runs only on a push to main; and `rulesets.sh` runs against a
fake `gh`.
