---
name: update-remote
description: Safely pull latest main (preserving local overrides) and update Docker containers on the remote Raspberry Pi Home Assistant instance. Trigger: /update-remote, "update remote", "update remote instance", "deploy to pi", "update pi04".
---

# Update Remote Instance Skill

Pull latest changes on the remote Raspberry Pi 4 (`nicholas@192.168.1.88`),
preserve tracked local overrides (`compose.yaml` `network_mode: host`,
`ha/configuration.yaml`), validate Compose config, and run `task update`.

## Inputs

- `[--host <user@host>]` (Optional): Remote SSH target (default:
  `nicholas@192.168.1.88`).
- `[--dir <remote_dir>]` (Optional): Remote repository path (default:
  `/home/nicholas/git/nicholaswilde/home-assistant`).
- `[--branch <branch>]` (Optional): Branch to pull on remote (default: `main`).
- `[--skip-update]` (Optional): Pull, re-apply local overrides, and validate
  `docker compose config --quiet` without running `task update`.

## Protocol

1. **Run remote update script**:

   ```bash
   ./scripts/update-remote.sh
   ```

   The script stashes tracked local overrides (`compose.yaml`,
   `ha/configuration.yaml`), pulls `--ff-only`, pops the stash back, validates
   `docker compose config --quiet`, runs `task update`, and prints `docker ps`.

2. **Handle stash pop conflict (Exit `4`)**:
   - Never drop the remote stash.
   - SSH to `nicholas@192.168.1.88`, inspect `git stash list` in
     `/home/nicholas/git/nicholaswilde/home-assistant`, resolve conflicts while
     keeping Pi-specific overrides (`network_mode: host`), then run
     `docker compose config --quiet && task update`.

3. **Verify health**:
   - Confirm containers are `Up` in `docker ps` output; inspect
     `docker compose logs --tail=20 <service>` if any container is still
     starting or unhealthy.

## Timing & Timers

Observed baseline on `pi04` (`192.168.1.88`) for `homeassistant:2026.12.0`
(`2.3GB` image):

- **`ctx_execute` MCP timeout (`180s`)**: Remote `git pull`, stash restore,
  and `docker compose config --quiet` finish quickly; pulling the `2.3GB` HA
  image continues on the Pi.
- **Image pull + extract**: ~`4m35s` (`~275s`) from start.
- **Container recreate (`docker compose up --force-recreate --build -d`)**:
  ~`5m05s` (`~305s`) from start.
- **`docker image prune -a -f` + `task update` exit + `esphome` `(healthy)`**:
  ~`5m45s` (`~345s`) from start (`60s + 30s + 30s` timers after the `180s`
  timeout).
- **HA LSIO first-boot (`fixing python package permissions`)**: ~`3m37s`
  (`~217s`) after container start (~`8m50s` total from update start).

Recommended `schedule` timers when `ctx_execute` times out at `180s`:

- **Large image (`homeassistant`, ~`2.3GB`)**: Schedule **one `180s` timer**
  to verify `task update` completion (~`6m` total elapsed). Add a **`240s`
  follow-up timer** after container creation (or **one `360s` timer** total
  after the `180s` timeout) to wait past LSIO first-boot permissions.
- **Smaller images (`mosquitto`, `zwave-js-ui`, `esphome`)**: Usually finish
  within `180s`; if `ctx_execute` times out, schedule **one `60s` timer**.
