---
name: marketplace-updates
description: Check and install pending Home Assistant Marketplace and update.* updates via hass-cli and Taskfile tasks. Trigger: /marketplace-updates, "check marketplace updates", "update marketplace", "task marketplace:check", "task marketplace:update".
---

# Marketplace Updates Skill

List or install pending Home Assistant Marketplace (and `update.*`) updates via
`hass-cli` and [`scripts/update-marketplace.sh`](../../../scripts/update-marketplace.sh).

## Prerequisites

- `hass-cli` and `jq` installed on `PATH`.
- `HASS_SERVER` and `HASS_TOKEN` exported in environment (never commit tokens).
- Admin user owning `HASS_TOKEN` has accepted the one-time warning in Home
  Assistant **Settings -> Marketplace**.

## Protocol

1. **List pending Marketplace updates (dry-run):**

   ```bash
   task marketplace:check
   ```

2. **Install pending Marketplace updates:**

   ```bash
   task marketplace:update
   ```

3. **Filter, expand scope, or notify (pass extra flags after `--`):**

   ```bash
   task marketplace:check -- --json
   task marketplace:check -- --all
   task marketplace:update -- --filter 'card|theme'
   task marketplace:check -- --notify mobile_app_phone
   ```

## Guidelines

- Default mode is dry-run (list-only); updates only install with `--install` or
  `task marketplace:update`.
- `HASS_CLI_TIMEOUT` defaults to `120`s to avoid `hass-cli`'s 5s timeout during
  GitHub release downloads.
- Never hardcode or commit `HASS_TOKEN`.
