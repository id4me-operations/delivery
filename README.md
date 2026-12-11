# delivery

Shared GitHub tooling for the id4me organisations: the AI reviewer that
approves pull requests, the lab deploy workflow, and the workflows and actions
other repos call. It is public so that other organisations can call them. It
holds no secret, and it changes only by pull request.

## GitHub organisations

id4me-operations owns id4me's GitHub tooling: this repo and the
id4me-reviewer, id4me-agent and satelle Apps. Every other id4me organisation
uses that tooling and owns none of it.

- **id4me-reviewer** reviews a pull request and posts its approval.
- **id4me-agent** is the identity agents push branches and open pull requests
  under. It cannot post a status or change a repository's rules.
- **satelle** publishes satelle's review and commit status.

Each organisation's rules (the rulesets every repo runs under, its
repositories and teams) are declared in Terraform in id4me-platform/github,
which a person applies with their own login. No App and no workflow sets them.

Adding an organisation:

1. Install the three Apps on it, for all repositories, from their public
   pages: https://github.com/apps/id4me-reviewer,
   https://github.com/apps/id4me-agent and https://github.com/apps/satelle.
2. Add the organisation to the Terraform in id4me-platform/github and apply
   it.

Nothing else is per organisation: the reviewer reviews any repo its App is
installed on.

## Setting up a machine for agents

Agents push branches and open pull requests as the id4me-agent App, never as
a person, with a token minted for one repository per use that lives at most
an hour. `agent/agent_app.py` mints it from the App's key in Infisical and is
git's credential helper for the id4me organisations. The machine needs
python3, git, openssl and gh, and an `infisical` sign-in (a person's login or
a machine identity's `INFISICAL_TOKEN`) that can read Infisical project
id4me-agent.

Clone this repo to a directory that stays put, and point git at the helper for
each organisation that has installed the App:

```
dir=${XDG_DATA_HOME:-$HOME/.local/share}/id4me-agent
git clone https://github.com/id4me-operations/delivery.git "$dir"
python3 "$dir/agent/agent_app.py" setup <org>...
```

git runs the helper from that clone, so move it only by setting up again.
Update it with `git -C "$dir" pull --ff-only`, or check out the commit your
factory pins. `setup` writes one git config file and includes it from
`~/.gitconfig` for every repository whose remote is in an organisation named:
the helper, the App's bot as commit author, and https kept for those
organisations when a `url.insteadOf` or `url.pushInsteadOf` rewrites
github.com to ssh. It refuses when a push there would still not go over https
through the helper.

Then, as the App:

```
python3 "$dir/agent/agent_app.py" gh <org>/<repo> -- pr create ...
git -c credential.helper= -c "credential.helper=!python3 $dir/agent/agent_app.py credential" -c credential.useHttpPath=true clone https://github.com/<org>/<repo>.git
```

`mint <org>/<repo>` shows what a token would be minted for and when it
expires, never the token. `check` is read-only: the live App's permissions
and owner, the rules of each organisation's default branches, and this
machine's routing. `agent_app.py --help` describes every command.

## The AI reviewer

Anyone with write access here asks for a review of one pull request:

```
gh workflow run pr-review.yml -R id4me-operations/delivery -f repo=<owner/repo> -f pr=<n>
```

The job reviews the pull request's title, body and diff against
`review/criteria.md` and the target repo's own `REVIEW.md`, read from its base
branch, so a pull request cannot lower its own bar. It posts APPROVE or
REQUEST_CHANGES on the head it reviewed and, with APPROVE, the status
`id4me-reviewer/approved` on that head. It posts nothing when the verdict is
unreadable, the head moved, or anything fails. Only this job, dispatched from
main on a GitHub-hosted runner, can read the App's key: it signs in to
Infisical with the job's OIDC token, through an identity bound to this
workflow on main.

Set up once: `scripts/identity.sh plan|apply reviewer`, which binds the
identity and sets the repository variables `REVIEWER_IDENTITY_ID` and
`REVIEWER_PROJECT_ID` the workflow reads.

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
holds any token, reads the app's lab deploy token from Infisical in the
folder named after the calling repository, pushes the image to the registry
`lab auth docker` names, tagged with the commit, and runs `lab deploy`. Tags
do not deploy: a commit reaches main only through a reviewed pull request,
and a tag does not. A new lab app needs only its deploy token in its
repository's folder.

Set up once: `scripts/identity.sh plan|apply lab-deploy`, which binds the one
identity to a push to main of an id4me-operations repository whose job is this
workflow on this repo's main.

## Shared workflows and actions

`riskelle.yml` scores a pull request with riskelle and posts a `riskelle`
status. `actions/rerun-lost` re-runs, once, a failed pull request check job
whose self-hosted runner GitHub lost, when the job is on the caller's
allow-list. A repo calls them at `main`:

```yaml
    uses: id4me-operations/delivery/.github/workflows/riskelle.yml@main
```

```yaml
      - uses: id4me-operations/delivery/actions/rerun-lost@main
        with:
          jobs: check
```

## Tests

`tests/run.sh` runs offline with no credentials, on every pull request and
push to main (`ci.yml`). Read it for what it checks.
