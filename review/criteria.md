# Review criteria for every repository id4me-reviewer reviews

These rules apply to every pull request the id4me-reviewer App reviews, in
id4me-operations and id4me-services. A repository adds its own in `REVIEW.md`
on its base branch.

## Reject when the diff has

1. **A secret.** A credential, key or token committed, printed, logged,
   written to a file, attached to evidence or passed on a command line where
   other processes can read it. Secrets live only in Infisical.
2. **Self-approval or a lowered bar.** A way for a change to approve itself,
   to change who approves, or to weaken a gate that judges it. Examples: risk
   rules read from the PR instead of the target branch, a review or check that
   can be skipped, a gate that fails open, or branch protection loosened.
3. **Personal information in tests or evidence.** Test evidence holds only
   pass or fail and test names, never search text, queries, results or user
   data.
4. **A rebuild for production.** prd runs the image that passed stg, by its
   version. Rebuilding for prd, or deploying an older version over a newer one,
   is a defect.
5. **prd acting before prd exists.** prd promotion stays inert until prd is
   provisioned.
6. **A defect that must not ship.** The changed code fails, or judges wrongly,
   on its normal path: a workflow or action that breaks consuming repositories,
   a script that cannot run, or data loss.

## Do not reject for

- Style, naming or structure that works.
- Missing nice-to-haves. List them as considerations, which never hold a
  pull request; only what it must change before it lands is blocking.
- Requirements that neither these rules, `REVIEW.md` nor the PR's own stated
  intent contain.
