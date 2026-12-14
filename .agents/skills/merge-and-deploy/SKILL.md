---
name: merge-and-deploy
description: Merge a GitHub PR by number into main, push, and update the remote Raspberry Pi Home Assistant instance. Trigger: /merge-and-deploy, "merge and deploy", "merge pr and update remote", "merge pr and deploy".
---

# Merge and Deploy Skill

Merge an open pull request into `main`, push to `origin`, verify PR state,
and update the remote Raspberry Pi 4 Home Assistant instance.

## Inputs

- `<pr_number>` (Required): Numeric GitHub PR identifier (e.g., `552`).
- `[--base <branch>]` (Optional): Target base branch (defaults to PR base
  branch, fallback `main`).
- `[--merge|--squash]` (Optional): Merge strategy (defaults to `--merge` /
  `--no-ff`).
- `[--host <user@host>]`, `[--dir <remote_dir>]` (Optional): Remote target
  overrides.
- `[--no-deploy]` (Optional): Merge and push only; skip remote update.

## Protocol

1. **Run merge and deploy script**:

   ```bash
   ./scripts/merge-and-deploy.sh <pr_number>
   ```

   Automatically stashes local tracked changes before merging and restores
   them via `git stash pop` after pushing (before remote deployment).

2. **Handle conflicts**:
   - **Exit `3` (local merge conflict)**: Inspect `git diff --name-only
     --diff-filter=U`, resolve conflict markers, stage resolved files, run
     `git commit --no-edit` and `rtk git push origin main`, restore any
     auto-stashed changes (`git stash pop`), then run
     `./scripts/update-remote.sh`.
   - **Exit `4` (remote stash pop conflict)**: Do NOT drop the stash on the
     remote host. SSH to the Pi, inspect `git stash list`, resolve
     `compose.yaml` / `ha/configuration.yaml` conflicts preserving local
     overrides (`network_mode: host`, packages), then run
     `docker compose config --quiet && task update`.
   - **Exit `5` (local stash pop conflict)**: PR is already merged and
     pushed. Do NOT drop the local stash; inspect `git stash list`, resolve
     conflicts locally, then run `./scripts/update-remote.sh`.

3. **Verify remote containers**:
   - Confirm updated image tag is `Up` in `docker ps` output.

   - Large `homeassistant` pulls (~`2.3GB`) exceed the `180s` `ctx_execute`
     timeout on `pi04`: schedule **one `180s` timer** for `task update`
     completion (or **`360s`** to also wait past LSIO first-boot permissions);
     use **`60s`** for smaller images if timed out. See
     [`update-remote`](../update-remote/SKILL.md#timing--timers).

   - If any container is `starting` or unhealthy, inspect logs:

     ```bash
     ssh nicholas@192.168.1.88 \
       'cd /home/nicholas/git/nicholaswilde/home-assistant && \
        docker compose logs --tail=20 <service>'
     ```

4. **Report terse summary**:
   - PR `#<pr_number>` merge/push/state, remote pull/stash status,
     `task update`, and running container statuses.
