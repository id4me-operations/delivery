# Review criteria for id4me-delivery

This repo holds id4me-operations' protection: what it declares is what every
other repo's pull requests must pass. Refuse a pull request that:

1. Adds a bypass actor to a ruleset, removes a rule, or drops a required status.
2. Adds a required status without an `integration_id`.
3. Adds a workflow, App or token that writes a ruleset: they are applied with
   a signed-in login, from the declarations on main.
4. Lets a lab deploy token reach a log, a file, an output or any job but
   lab-deploy.yml's on a push to main.
5. Lets lab-deploy.yml deploy anything but a push to main, or read another
   repo's token.
6. Lets a workflow here run on a self-hosted runner.
7. Changes a script without a test in `tests/` that pins the change.
8. Adds a comment to a script, workflow or JSON file.
9. Lets the reviewer App key, an installation token it mints or the model
   credential reach a log, a file, an output or any job but pr-review.yml's,
   or lets pr-review.yml run from anything but a dispatch on main, or on a
   self-hosted runner.
10. Widens the reviewer identity's OIDC binding beyond pr-review.yml on this
    repo's main, or makes any other identity a member of the reviewer's
    project.
11. Lets the review read the target repo's rules from the pull request
    rather than its base branch, or post a verdict on a head it did not
    review.
12. Adds what a public repo must not carry: an email address, a satelle or
    Jira id, an internal host or Azure resource name, a machine name, an id
    a repository variable can carry, a dated note, or a fact that goes stale
    (a count, a version or what is installed where) where a command can be
    named to read it. `tests/run.sh` refuses the patterns it can see.
