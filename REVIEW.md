# Review criteria for delivery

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
