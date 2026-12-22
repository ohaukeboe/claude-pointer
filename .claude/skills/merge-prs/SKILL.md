---
name: merge-prs
description: Check open pull requests of this repo together and merge the ones that pass. Use when the user asks to go through, test, review or merge open PRs, Dependabot PRs or dependency updates.
---

# Check and merge PRs

This repo has no CI. `scripts/check-prs.sh` is the only safety net.

1. List the open PRs with the GitHub MCP tool `list_pull_requests`. Pass `fields` (`number`, `title`, `user`, `head`, `draft`): the bodies of Dependabot PRs overflow the output. `gh` has no login in the sandbox, and `git fetch origin` fails because SSH keys are hidden.
2. If a PR is not from Dependabot or the user, read its diff before you run it. The script runs the code of the PR.
3. Run the script with all PR numbers. It takes 1 to 2 minutes and needs `allowed_domains` `github.com` and `registry.npmjs.org`:

   ```bash
   bash scripts/check-prs.sh 12 14 15
   ```

   It merges the PRs onto `main` in a temporary clone, runs every gate, and prints new install warnings and the audit counts.
4. If something fails, find the cause before you merge:
   - Run the script without numbers. If `main` fails the same way, the PRs are not the cause.
   - If only the combination fails, leave out the suspect PR and run it again. Read the release notes of that package for breaking changes.
   - A browser test that passes in some repeats is random. Report its rate; do not call the run green.
   - `CONFLICT` means that the PR was not tested. Merge the others first. Dependabot then rebases its PR within minutes; check it again after that.
5. If a PR needs a code change, make the change in the checkout, test it with `--with-local` before the PR numbers, then ask. "Merge the PRs" is not permission to commit to a branch.
6. Merge one PR at a time with `merge_pull_request`: `merge_method: squash`, and `expectedHeadSha` set to the sha that the script printed. This refuses a PR that changed after the test.
7. Run the `git fetch` command that the script printed last. If the hash differs from the tested tree, run the script again without numbers.
8. List the open PRs again. Dependabot often opens or rebases one after a merge.
9. Report what you merged, what you left open and why, random failures, and the remaining audit count. Tell the user to run `git pull --ff-only` and `npm ci`.
