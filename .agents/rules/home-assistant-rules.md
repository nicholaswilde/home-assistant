# Home Assistant Infrastructure Rules

## Operational Commands

- **Remote Host (from non-Pi workstation)**: Run `./scripts/update-remote.sh` (or `./scripts/merge-and-deploy.sh <pr>` to merge PR + deploy) targeting `nicholas@192.168.1.88`; manual fallback: `ssh nicholas@192.168.1.88`, `cd /home/nicholas/git/nicholaswilde/home-assistant`, `git pull`, `task update` (or `task upgrade`).
- **Remote Update Timers (after `180s` `ctx_execute` timeout)**: For `homeassistant` (~`2.3GB`), schedule one `180s` timer for `task update` completion (~`5m45s` total) and `+240s` (or `360s` total post-timeout) for LSIO first-boot permissions (~`3m37s`); use `60s` for smaller images.
- Always use `task` for standard operations (`task up-d`, `task restart`, `task update`, `task watch`, `task ps`, `task stop`, `task down`).
- **Marketplace Updates**: Run `task marketplace:check` (dry-run) or `task marketplace:update` (wraps `./scripts/update-marketplace.sh` using `hass-cli`).
- Shell into containers via `task bash-ha` or `task bash-esphome`.
- Verify Home Assistant config before restarting: `docker compose exec homeassistant ha core check`.

## Secrets Management (SOPS + Age)

- **Encrypt before commit**: Run `task enc` after modifying `./ha/secrets.yaml`, `./ha/html5_push_registrations.conf`, `./esphome/secrets.yaml`, `./zwave/settings.json`, or `./.env`.
- **Decrypt before run**: Run `task dec` before starting services.
- **Never commit plaintext**: Keep `.env`, `secrets.yaml`, `html5_push_registrations.conf`, `zwave/settings.json`, and `password.txt` out of git. Always use `!secret` in YAML or env vars.

## YAML & Naming Conventions

- **Indentation**: 2 spaces, no tabs. Keep `ha/configuration.yaml` minimal; split domains via `!include`.
- **Entities**: Use `snake_case` IDs (`sensor.living_room_temperature`), Title Case friendly names (`Living Room Temperature`). Keep entity IDs stable.
- **Comments**: Explain complex template sensors, automations, or non-obvious config.
- **Default Notification Target (Mailrise)**: When notification target not explicitly stated, default to Mailrise via `action: notify.send_message` with `target.entity_id: notify.mailrise_email_mailrise_xyz`.

## Boundaries

- Ask before modifying `Taskfile.yml` or `compose.yaml` network/volume settings, adding services, bumping major service versions, or refactoring file layout.
- Commits closing GitHub issues must contain `Fixes #<number>`.
