# id4me-delivery

Shared GitHub tooling for the id4me organisations: the rules every
id4me-operations repo runs under, declared as code; the AI reviewer that
approves pull requests; the lab deploy workflow; and the workflows and actions
other repos call. It is public so that other organisations can call them. It
holds no secret, and it changes only by pull request.

## What is here

```
rulesets/main.json            the org ruleset on every repo's default branch
rulesets/release-tags.json    v* tags cannot be moved or deleted
scripts/rulesets.sh           check (read-only) or apply the rulesets on every repo, from id4me-delivery's main
scripts/identity.sh           the Infisical OIDC identities of the lab deploy and the reviewer (plan or apply)
scripts/lab-token.sh          stores a lab app's deploy token where lab-deploy.yml reads it, or retires a folder
scripts/lib.sh                shared: the org and the gh command
.github/workflows/ci.yml      check: tests/run.sh on every pull request and push to main
.github/workflows/lab-deploy.yml   reusable: a push to a repo's main builds, pushes and deploys its lab app
.github/workflows/pr-review.yml    dispatched: the AI review of one pull request, posted as id4me-reviewer
.github/workflows/riskelle.yml     reusable: riskelle's score on a pull request, called by every repo here and the id4me-services repos
.github/workflows/risk.yml         this repo's own call of riskelle.yml on every pull request, on pull_request
callers/risk.yml                   the caller every private repo copies, on pull_request_target
review/                       the review: run.sh, app-token.sh, review.sh, facts.sh (the process facts from the satelle ledger), prompt.md, criteria.md and their tests
actions/rerun-lost/           re-runs once a PR check job whose self-hosted runner was lost
agent/                        the id4me-agent tool: agent_app.py, flow_http.py and their tests
tests/run.sh                  offline checks against a fake gh, run by ci.yml
```

## GitHub organisations

id4me-reviewer and id4me-agent are id4me's GitHub Apps, and satelle is
satelle's. `gh api apps/<slug> --jq .owner.login` reads who owns each one.
Other organisations install the Apps and call this repo's workflows and
actions; this repo is public so that they can, and it holds no secret.

Adding an organisation:

1. Install the three Apps on it, for all repositories, from their public pages
   (https://github.com/apps/id4me-reviewer, https://github.com/apps/id4me-agent,
   https://github.com/apps/satelle) or the dashboard's Apps page.
2. Give its repos their own rules. The rulesets here are id4me-operations'
   own (`rulesets/`, applied with `scripts/rulesets.sh`, below).

Nothing else is per organisation: the reviewer reviews any repo its App is
installed on, dispatched from this repo's pr-review.yml.

Done once, not per organisation:

- the reviewer's Infisical identity, `scripts/identity.sh apply reviewer`,
  which also sets the repository variables `REVIEWER_IDENTITY_ID` and
  `REVIEWER_PROJECT_ID`;
- the lab deploy's Infisical identity, `scripts/identity.sh apply lab-deploy`;
- this repo public, with every outside contributor's fork pull request
  needing approval before its workflows run;
- who owns each App: `gh api apps/<slug> --jq .owner.login`.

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
git clone https://github.com/id4me-operations/id4me-delivery.git "$dir"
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
git -c url.https://github.com/<org>/.insteadOf=https://github.com/<org>/ -c credential.helper= -c "credential.helper=!python3 $dir/agent/agent_app.py credential" -c credential.useHttpPath=true clone https://github.com/<org>/<repo>.git
```

`mint <org>/<repo>` shows what a token would be minted for and when it
expires, never the token. `check` is read-only: the live App's permissions
and owner, the rules of each organisation's default branches, and this
machine's routing. The clone line keeps https for a repository with no remote
yet, which setup's include does not cover. `agent_app.py --help` describes
every command.

## The rulesets

`rulesets/<name>.json` is the body of GitHub's repository ruleset API. Each
one is applied to every repo of the organisation, as a repository ruleset of
that repo, the way satelle protects orbelle/satelle-server. A repository ruleset
needs only repo admin, not admin:org. `main`:

- on the default branch: no deletion, no force push;
- merge or squash only, through a pull request;
- required statuses, strict, each pinned to its app (`integration_id`), so no
  other source can satisfy it:
  - `check`, the repo's own CI (GitHub Actions);
  - `riskelle`, riskelle's score of the head, posted by the repo's
    `.github/workflows/risk.yml` through `riskelle.yml` (GitHub Actions),
    so no pull request merges unscored;
  - `id4me-reviewer/approved`, the AI reviewer's approval of the head
    (id4me-reviewer). Every repo here is internal, so it is the only
    approval required;
- no bypass actors, so an admin is held to it too.

`release-tags` refuses moving or deleting a `v*` tag.

No App and no workflow sets these rules. They are applied with a signed-in
login that is admin of the repos, always from the declarations on id4me-delivery's
main, never from a working tree, so only a merged change is ever applied:

```
scripts/rulesets.sh check [repo...]   # read-only; one line per difference, exit 1
scripts/rulesets.sh apply [repo...]   # refused in a workflow; creates or updates, then checks
```

With no repo named, both cover every repo of the organisation that is not
archived. While `main` requires `riskelle`, `apply` writes nothing to a repo
whose default branch has no `.github/workflows/risk.yml` to post it, or where
that file cannot be read: it says so and exits non-zero, so no repo is held by
a status it cannot post and what is applied is always the declaration. A repo's
caller lands first, then `apply <repo>`. `check` also reports a repo whose
`risk.yml` differs from this repo's on main, the model every caller copies,
since a changed caller can post a `riskelle` status the model would not. A new
repo gets its rulesets once its caller is on main:
`scripts/rulesets.sh apply <repo>`. `check` is the drift check; the factory's
doctor runs the same comparison read-only.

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
    uses: id4me-operations/id4me-delivery/.github/workflows/lab-deploy.yml@main
    with:
      app: <lab app>
```

It refuses any run that is not a push to main, builds the image before it
holds any token, reads the app's lab deploy token from Infisical project
lab-deploy-tokens, Production, `/<repo>` (the calling repository's name),
pushes the image, tagged with the commit, to the registry `lab auth docker`
names, and runs `lab deploy`. Tags do not deploy: an agent can create a tag, so a tag
deploy could ship a commit nobody approved, while a commit reaches main only
through the ruleset.

One Infisical identity, id4me-operations-lab-deploy (`scripts/identity.sh
apply lab-deploy`), serves every lab app. It accepts only a GitHub OIDC token of a push
to main of an id4me-operations repository whose job is this workflow on this
repo's main (`repository_owner_id`, `event_name`, `ref`, `ref_type` and
`job_workflow_ref` claims). The organisation is bound by its id; GitHub's
token carries no id for the called workflow's repository, so
`job_workflow_ref` names this repo, and a rename of this repo needs
`scripts/identity.sh apply lab-deploy` before its first deploy. The token's
folder is the calling repository's name, so renaming an app repo means
renaming its folder in lab-deploy-tokens too. Infisical's free plan has no path-scoped grants,
so the identity may read the whole project; what a run reads is fixed by this
workflow, which reads only its own repository's folder and which no other repo
can change. A new lab app needs only its token in `/<repo>`.

The token is stored by one script, never by hand, run from a checkout of this
repo's main by a person or agent signed in to lab and to Infisical:

```
LAB_DEPLOY_PROJECT_ID=<lab-deploy-tokens project> scripts/lab-token.sh store <repo> <lab app>
LAB_DEPLOY_PROJECT_ID=<lab-deploy-tokens project> scripts/lab-token.sh retire <folder>
```

`store` creates a deploy-scoped token for the lab app (`lab tokens create
<app> --scope deploy --name github-deploy`), creates `/<repo>` in the
Production environment when it is missing and sets `LAB_API_TOKEN` there.
The token stays in the script's memory and reaches infisical through a pipe
(`LAB_API_TOKEN=@/dev/fd/3`): it is never written to a file, never on a
command line and never printed. If it cannot be stored, the new token is
revoked. `retire` removes
`LAB_API_TOKEN` and the folder `/<folder>`, as after a repo rename. Once
lab trusts GitHub's OIDC token directly, the stored token goes away.

## The AI reviewer (`pr-review.yml`, `review/`)

The id4me-reviewer App is the only
approver of an id4me-operations repo and the approver id4me-services pins.
Its approval is posted by one job, after an independent review that runs
inside that job, so no developer, session or machine can mint one.

- **Asking for a review.** Anyone with write here may dispatch it; only the
  job can post:
  `gh workflow run pr-review.yml -R id4me-operations/id4me-delivery -f repo=<owner/repo> -f pr=<n>`.
- **riskelle's score.** review.sh reads the head's `riskelle` status, posted
  by github-actions[bot], hands it to the reviewer as `riskelle.txt` and
  starts the review with it (`riskelle: <Level> · <total> / 100`, `not
  scored` or `not read`). Two different successful scores on the head read
  `not trusted`. A PR that changes `.github/` keeps its score, with a note
  saying whether the base's risk.yml posted it on `pull_request_target` (the
  private repos) or the PR's own on `pull_request` (this public repo).
- **The PR-approve gate (id4me-operations).** Who raises or approves a pull
  request does not matter; whether the process was followed does. So for a
  repo of id4me-operations
  (`review/ledger-project.sh` names its satelle.dev project) the review checks
  facts as well as code. `review/facts.sh` reads the story the PR's title names
  (`ID-<n>: <what> (<story id>)`) from the factory's satelle ledger, with
  satelle.dev's `get_item`, and states each fact as `- <fact>: holds` or
  `- <fact>: fails: <why>`:
  - **raised**: the story is on the ledger and claims this PR with its tag
    `pr:<repo>/<n>` (the factory's pr-open gate sets it for the factory's own
    PRs; a story's PR in another repo is tagged by its worker);
  - **proceed**: its first move left its start state through gates that all
    accepted (the story was reviewed and marked to proceed);
  - **gates**: every later move passed every gate its deciding attempt ran,
    and none was forced;
  - **state**: it is in its delivery, not in its start state, blocked, in
    decision, done or cancelled;
  - **riskelle**: the head's newest `riskelle` status from
    github-actions[bot] is a success with a score.

  The review APPROVES only when every fact holds, the code review accepts and
  no `FOLLOW-UP:` is open; otherwise it posts REQUEST_CHANGES naming each
  failed fact and open follow-up. Who wrote the change or raised the PR does
  not matter. A change request for a failed fact is reviewed again when the
  review is asked again at the same head, so a fact fixed on the ledger needs
  no new push. An unreadable ledger posts nothing.
- **The ledger token.** No secret: run.sh asks GitHub for the job's OIDC token
  (audience `satelle.dev`) and exchanges it at satelle.dev
  (`AgentService/ExchangeWorkloadToken`) for a read-only agent token of at most
  an hour. satelle.dev accepts the exchange only through the trust record of the
  read-only agent `id4me-reviewer-ledger` in the id4me-operations workspace:
  issuer `https://token.actions.githubusercontent.com`, subject
  `repo:id4me-operations@<org-id>/id4me-delivery@<repo-id>:ref:refs/heads/main`,
  audience `satelle.dev`. GitHub writes this repo's subject in its immutable
  form, naming the organisation and the repository with their ids, so a trust
  in the name form (`repo:id4me-operations/id4me-delivery:ref:refs/heads/main`)
  never matches. `gh api repos/id4me-operations/id4me-delivery --jq
  '"\(.owner.id) \(.id)"'` reads the two ids, and run.sh names the whole
  subject when the exchange is refused. The token is masked, never written, and unset for the
  reviewer.
- **Blocking items and considerations.** The reviewer sorts what it finds into
  two lists: `blocking`, what this PR must change before it lands (a breach,
  a defect, or work its own change leaves undone), and `considerations`, which
  are listed and never hold it. Each blocking item is posted as a line
  `FOLLOW-UP: <file>:<line>: <what to do>`, the marker the factory's gates
  read; an approval carries no such line. So that reviews converge, the
  reviewer is given the PR's conversation so far (`earlier.md`: every earlier
  review, comment and line comment, oldest first). It does not repeat an
  earlier consideration or a note an answer covers, and it repeats an earlier
  blocking item only while it is undone and unanswered.
- **A workflow that could replace riskelle's status.** In an id4me-operations
  repo, the riskelle fact also fails when any workflow at the head, changed or
  not, runs from the PR's own branch (any trigger but `pull_request_target`,
  or `workflow_call` when no workflow in the repo calls it as
  `./.github/workflows/...`) with a token that may write statuses or cancel runs:
  `statuses: write`, `actions: write`, `write-all`, or no top-level
  `permissions` block. Every repo's CI refuses a workflow without one, so an
  ordinary CI edit passes. That is the one way a PR could cancel risk.yml's run and post its own
  `riskelle` status. In public id4me-delivery, whose own risk.yml runs on
  `pull_request`, the fact skips that risk.yml while the PR leaves it
  unchanged, and fails a PR that changes it. The grants are read from each
  workflow's YAML (its top-level and job-level `permissions`), so a grant named
  only in a step's text is none, and a workflow that does not parse fails the
  fact. The gate reads it from the diff, at the head, rather than
  tying each status to its run with `actions: read`, which id4me-reviewer's
  token does not have. The fix is in the PR itself: run that workflow on
  `pull_request_target`, or give it permissions that cannot write statuses or
  actions.
- **What it reviews.** The PR's title, body and diff, against
  `review/criteria.md` and the target repo's own `REVIEW.md`, read from its
  base branch so a PR cannot lower its own bar. The reviewer is `claude -p`
  with read-only tools on copies of those files (`review/prompt.md`).
- **What it posts.** APPROVE, or REQUEST_CHANGES with the notes, pinned to the
  head it reviewed, and with an APPROVE the status `id4me-reviewer/approved`
  on that head. Nothing when the verdict is unreadable, the head moved, or
  anything fails.
- **Where the key lives.** Infisical project id4me-delivery-reviewer, `ci:/`:
  `ID4ME_REVIEWER_APP_ID`, `ID4ME_REVIEWER_APP_KEY` and
  `CLAUDE_CODE_OAUTH_TOKEN`. The identity id4me-operations-pr-reviewer
  (`scripts/identity.sh apply reviewer`) is a viewer of it and accepts only a
  GitHub OIDC token of a dispatch of this repo's pr-review.yml on main
  (`repository_id`, `repository_owner_id`, `event_name`, `ref` and
  `job_workflow_ref` claims). The repository and the organisation are bound
  by id; GitHub's token carries no id for the workflow file's repository, so
  `job_workflow_ref` names this repo, and a rename of this repo or the
  organisation needs `scripts/identity.sh apply reviewer` before the next
  review. The apply also sets the repository variables the workflow reads:
  `REVIEWER_IDENTITY_ID`, the identity, and `REVIEWER_PROJECT_ID`, the
  project. The job runs on `ubuntu-latest`, so the key exists only in a
  throwaway VM.

## riskelle, and the id4me-services repos

`riskelle.yml` scores a pull request with riskelle and posts a `riskelle`
status, always `success`. Every id4me-operations repo calls it from
`.github/workflows/risk.yml` on a pull request's open, push and reopen, and
`main` requires its status. The status is always `success`, so requiring it
proves that the head was scored, not that the score is low; id4me-reviewer
weighs the score itself.

The private repos copy `callers/risk.yml` byte for byte, and
`scripts/rulesets.sh check` flags a repo whose copy differs. It runs on
`pull_request_target`, so GitHub takes it from the base branch, not from the
pull request: a PR cannot change what scores it, even one that changes
`.github/`. Because GitHub runs a `pull_request_target` workflow only from the
base branch, the PR that adds a repo's caller is not scored by it: each caller
lands before main requires `riskelle` there.

This repo is public, and GitHub restricts `pull_request_target` on public
repositories by default (an Actions policy would have to allow it, and
it keeps the default). So this repo's own `.github/workflows/risk.yml`
runs on `pull_request`, and tests/run.sh holds it to `callers/risk.yml` but
for that trigger line, and holds every workflow here off `pull_request_target`
and `workflow_run`. A PR here runs its own copy, so its score is only as
trustworthy as its diff. That trust rests on two things. A fork PR gets a
read-only token, so it cannot post a status: its own run cannot post one
either, so a fork PR here is never scored, review.sh says `not scored`, and
once `main` requires `riskelle` it cannot merge until someone with write access
re-opens its change from a branch in this repo. And the fact gate's riskelle rule
fails a PR that adds or changes a workflow running from its own
branch with a write grant. review.sh says which case a `.github/` PR is in.

Both files call `riskelle.yml` at a pinned commit of this repo's main, so a
later change here reaches a repo only through a reviewed change of its pin.
riskelle.yml checks out the base branch with full history and reads the PR's
head only as commits to score, never running anything from it. It is given no
secret, only its token's `contents: read`, `statuses: write` and
`pull-requests: write`, granted on its one job. risk.yml, callers/risk.yml and
riskelle.yml declare a top-level `permissions: {}`.

Audited as pinned. riskelle.yml at the pin is this
tree's but for its top-level `permissions: {}`, which runs nothing. It runs
actions/checkout at 08c6903 with no `ref`, which checks out the base branch on
`pull_request_target` and the merge ref on `pull_request`. bobmcallan/riskelle
at 86c2ade (v0.21.0) installs the v0.21.0 release binary with that release's
install.sh. Its scripts/github-pr.sh runs only `riskelle score --base
origin/<base> --head <head sha>`, gh and jq, posts the status to the head sha
from the event as `<Level> · <total> / 100`, and runs nothing from the head's
tree. riskelle reads no configuration from the working tree either: its only
repo setting, `.risk/rules.json`, is read from the base commit's objects. Its
report names the commit it was read at, the base's, so the merge tree that
`pull_request` checks out here cannot change how a PR is scored (riskelle's
README, Rules; seen in a local v0.21.0 run against id4me-labs, whose report read
"rules `.risk/rules.json` at" the base commit). tests/run.sh pins both commits, so a change to either is a reviewed
change here, and it needs the audit again.

`actions/rerun-lost` re-runs, once, a failed PR check job whose self-hosted
runner GitHub lost, when the job is on the caller's allow-list. A repo calls it
at `main`:

```yaml
      - uses: id4me-operations/id4me-delivery/actions/rerun-lost@main
        with:
          jobs: check
```

The id4me-services repos call `riskelle.yml@main` on `pull_request`. There
id4me-reviewer reads riskelle's level to decide `id4me-reviewer/approved`
(review.sh, for each organisation in `LEVEL_GATED_ORGS`, by default
id4me-services; the owner is `OWNER_APPROVER`, by default bobmcallan):

- at Low or approved-by-rule, its own approval sets the status, unless the
  owner requested changes at that head;
- at Medium or High, and for a head that is unscored, whose score is not read
  or not trusted, or whose newest `riskelle` status is not a success (each
  read as High), the status is set only once the owner's latest verdict is an
  approval of that exact head, and an approval by the PR's own author does not
  count. Until then the review is still posted, as an approval with the line
  `riskelle <Level>: id4me-reviewer/approved waits on <owner>'s approval of
  <head>`, and no status is set. Asked again at a head it approved, review.sh
  sets the status once the owner's approval is in, without a second review.

In id4me-operations the reviewer's approval alone sets the status at every
level.

## Tests

```
tests/run.sh
```

Offline, no credentials: every script is valid, executable and
shellcheck-clean; no file carries a comment; the rulesets keep their
invariants (repository rulesets on the default branch, no bypass, both statuses
required and pinned); no workflow applies
a ruleset or holds an App key; the workflows run on GitHub-hosted runners; the
lab deploy runs only on a push to main; pr-review.yml runs only by dispatch
from main; `rulesets.sh` runs against a fake `gh`; `identity.sh` runs against
a fake Infisical and `gh`; `lab-token.sh` runs against a fake `lab` and
`infisical` and keeps the token out of every file, command line and output;
no file carries what a public repo must not (an email address, a satelle or
Jira id, an internal host, a machine name, a date, or an id a repository
variable can carry); and the review and rerun-lost tests pass.
