# Review criteria for delivery

This repo holds id4me-operations' protection: what it declares is what every
other repo's pull requests must pass. Refuse a pull request that:

1. Adds a bypass actor to a ruleset, removes a rule, or drops a required status.
2. Adds a required status without an `integration_id`.
3. Lets the guard App's key, an installation token or a lab deploy token reach
   a log, a file, an output or a job that does not run from main.
4. Lets a workflow here run on a self-hosted runner or off main where it holds
   the guard App's token.
5. Lets lab-deploy.yml deploy a commit that is not on main, or read another
   repo's token.
6. Changes a script without a test in `tests/` that pins the change.
7. Adds a comment to a script, workflow or JSON file.
