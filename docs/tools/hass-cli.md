---
tags:
  - tools
---

# :material-console: hass-cli

[`hass-cli`][1] wraps the Home Assistant REST and WebSocket APIs for live
debugging, Jinja2 template testing, automation triggering, integration
inspection, and workstation presence/keybinding hooks via `./scripts/debug-ha.sh`,
`./scripts/hook-ha.sh`, and `Taskfile.yml`.

## Installation

Install `homeassistant-cli` using [`uv`][2]:

=== "uv tool (Recommended)"

    ```shell
    uv tool install homeassistant-cli
    ```

    Ensure `$HOME/.local/bin` is on your `PATH` (run `uv tool update-shell` if
    needed). Upgrade later with:

    ```shell
    uv tool upgrade homeassistant-cli
    ```

=== "Ephemeral (uvx)"

    ```shell
    uvx --from homeassistant-cli hass-cli --version
    ```

Helper scripts (`./scripts/update-marketplace.sh`, `./scripts/health-check.sh`,
and `./scripts/notify-ha.sh`) also require `jq` on `PATH`.

Verify the installation:

```shell
hass-cli --version
```

## Setup

### 1. Create a Long-Lived Access Token

1. Open Home Assistant and select your user profile (bottom-left sidebar).
2. Open the **Security** tab and scroll to **Long-lived access tokens**.
3. Select **Create token**, enter a name (e.g., `hass-cli`), and copy the token
   immediately.

!!! note

    Running `task marketplace:update` requires the admin user owning
    `HASS_TOKEN` to have accepted the one-time Marketplace warning in the Home
    Assistant UI.

### 2. Configure Environment Variables

Set `HASS_SERVER`, `HASS_TOKEN`, and optionally `HASS_CLI_TIMEOUT` in your shell
environment:

- `HASS_SERVER`: Home Assistant URL (e.g., `https://homeassistant.local:8123`
  or `http://192.168.1.88:8123`).
- `HASS_TOKEN`: Long-lived access token created above.
- `HASS_CLI_TIMEOUT`: Request timeout in seconds (defaults: `5` in raw
  `hass-cli`, `30` in `debug-ha.sh`/`reload-ha.sh`/`restart-ha.sh`, `10` in
  `hook-ha.sh`, `120` in `update-marketplace.sh`).

```shell
export HASS_SERVER="https://homeassistant.local:8123"
export HASS_TOKEN="your-long-lived-access-token"
export HASS_CLI_TIMEOUT=30
```

Alternatively, store variables in a `chmod 600` env file and source it when
needed, or retrieve them via `pass`. For desktop keybindings and systemd hooks,
see [Credentials for Non-Interactive Hooks](#credentials-for-non-interactive-hooks).

!!! warning

    Never commit `HASS_TOKEN` or plaintext credential files to Git.

### 3. Verify Connection

Confirm `hass-cli` can reach and authenticate against your instance:

```shell
hass-cli info
hass-cli config release
hass-cli state list 'sun.*'
```

If Home Assistant uses a self-signed TLS certificate, pass `--cert <path.pem>`
or `--insecure`.

### 4. Shell Completion (Optional)

Enable shell tab-completion for `hass-cli`:

=== "Bash"

    Add to `~/.bashrc`:

    ```shell
    eval "$(_HASS_CLI_COMPLETE=bash_source hass-cli)"
    ```

=== "Zsh"

    Add to `~/.zshrc`:

    ```shell
    eval "$(_HASS_CLI_COMPLETE=zsh_source hass-cli)"
    ```

=== "Fish"

    Save to `~/.config/fish/completions/hass-cli.fish`:

    ```shell
    _HASS_CLI_COMPLETE=fish_source hass-cli > ~/.config/fish/completions/hass-cli.fish
    ```

### Common Script Flags

Common flags accepted by all `debug-ha.sh` and `task ha:*` commands:

- `-o, --output <fmt>`: `json`, `yaml`, `table`, `auto`, or `ndjson`
- `--dry-run`: print planned `hass-cli` command without executing

## Stream Live Events

Watch real-time Home Assistant events (`state_changed` by default):

```shell
task ha:events
task ha:events -- call_service
task ha:events -- all
```

Raw `hass-cli` equivalents:

```shell
hass-cli event watch state_changed
hass-cli event watch call_service
hass-cli event watch
```

## Test Jinja2 Templates

Evaluate Jinja2 expressions against live Home Assistant state before committing
changes to `ha/templates.yaml`:

```shell
echo "{{ states('sensor.lights_on') }}" | task ha:template
task ha:template -- -f /tmp/test.j2
./scripts/debug-ha.sh template "{{ states('sensor.lights_on') }}"
```

!!! note

    `task ha:template` must receive Jinja2 expressions via stdin or `-f <file>`
    because `go-task` evaluates `{{ ... }}` inside CLI arguments as Go
    templates. Running `./scripts/debug-ha.sh template "..."` directly avoids
    this.

Raw `hass-cli` equivalent:

```shell
hass-cli template <(echo "{{ states('sensor.example') }}")
```

## Trigger Automations

Run an automation manually (`automation.` prefix added automatically):

```shell
task ha:trigger -- example_automation
task ha:trigger -- automation.example_automation
task ha:trigger -- --dry-run example_automation
```

Raw `hass-cli` equivalent:

```shell
hass-cli service call automation.trigger --arguments entity_id=automation.example_automation
```

## Inspect Integrations

List config entries and filter by domain or title regex:

```shell
task ha:integrations
task ha:integrations -- sun
task ha:integrations -- -o json sun
```

Raw `hass-cli` equivalents:

```shell
hass-cli integration list
hass-cli integration list-unloaded
hass-cli integration list-disabled
```

## Workstation Presence & Keybinding Hooks

Use `./scripts/hook-ha.sh` (or `task ha:hook`) to toggle lights, activate scenes,
fire custom events from desktop keybindings, and report workstation lock/unlock
or systemd sleep/wake presence events.

### Credentials for Non-Interactive Hooks

Desktop shortcuts and systemd hooks run outside interactive shells, so
`hook-ha.sh` loads credentials in this order (without overwriting variables
already exported in the environment):

1. Exported `HASS_SERVER` and `HASS_TOKEN` in the process environment
2. `--env-file <path>` (or `$HA_ENV_FILE`), defaulting to
   `~/.config/hass-cli/env` (or `/etc/hass-cli/env` when `HOME` is unset)
3. Optional `pass` entries via `HA_PASS_SERVER` and `HA_PASS_TOKEN`

Create a restricted env file (`chmod 600`) for user or system hooks:

```shell
mkdir -p ~/.config/hass-cli
chmod 700 ~/.config/hass-cli
cat <<'EOF' > ~/.config/hass-cli/env
HASS_SERVER=https://homeassistant.local:8123
HASS_TOKEN=your-long-lived-access-token
HASS_CLI_TIMEOUT=10
# Optional companion scenes for presence events
HA_HOOK_LOCK_SCENE=office_away
HA_HOOK_UNLOCK_SCENE=office_work
EOF
chmod 600 ~/.config/hass-cli/env
```

Or store credentials in `pass` and reference them from the env file:

```shell
HA_PASS_SERVER=home-assistant/server
HA_PASS_TOKEN=home-assistant/token
```

### Desktop Keybindings

Toggle lights/entities, switch devices on/off, activate scenes, or fire custom
events:

```shell
./scripts/hook-ha.sh toggle light.office light.desk
./scripts/hook-ha.sh on switch.desk_fan
./scripts/hook-ha.sh off light.office
./scripts/hook-ha.sh scene office_focus
./scripts/hook-ha.sh event desk_shortcut --data '{"button":"f13"}'
task ha:hook -- toggle light.office
```

Example window-manager bindings (Sway/i3 and Hyprland):

```text
# Sway / i3 (~/.config/sway/config)
set $ha /path/to/scripts/hook-ha.sh --best-effort
bindsym $mod+F9 exec $ha toggle light.office
bindsym $mod+Shift+F9 exec $ha scene office_focus

# Hyprland (~/.config/hypr/hyprland.conf)
$ha = /path/to/scripts/hook-ha.sh --best-effort
bind = $mainMod, F9, exec, $ha toggle light.office
bind = $mainMod SHIFT, F9, exec, $ha scene office_focus
```

### Workstation Presence

Report `lock`, `unlock`, `sleep`, or `wake` (and systemd `pre`/`post`) states as
a `workstation_presence` event with JSON `{host, state, user[, mode]}`, plus an
optional companion scene:

```shell
./scripts/hook-ha.sh presence lock
./scripts/hook-ha.sh presence unlock --scene office_work
./scripts/hook-ha.sh presence sleep suspend --best-effort
```

#### Systemd Sleep/Wake Hook

Install `/usr/lib/systemd/system-sleep/99-hass-cli` (`chmod 755`) using an
`--env-file` readable by root (`/etc/hass-cli/env`, `chmod 600`) and
`--best-effort` so suspend/resume never blocks if Home Assistant is unreachable:

```bash
#!/usr/bin/env bash
exec /path/to/repo/scripts/hook-ha.sh \
  --env-file /etc/hass-cli/env \
  --best-effort \
  presence "$1" "${2:-}"
```

#### Lock/Unlock Triggers

Hook into `swayidle`/`hypridle` or monitor `org.freedesktop.ScreenSaver`:

```text
# swayidle / hypridle
lock '/path/to/repo/scripts/hook-ha.sh --best-effort presence lock'
unlock '/path/to/repo/scripts/hook-ha.sh --best-effort presence unlock'
```

```bash
HOOK="/path/to/scripts/hook-ha.sh"
rule="type='signal',interface='org.freedesktop.ScreenSaver',member='ActiveChanged'"
dbus-monitor --session "$rule" |
while read -r line; do
  case "$line" in
    *"boolean true"*)  "$HOOK" --best-effort presence lock ;;
    *"boolean false"*) "$HOOK" --best-effort presence unlock ;;
  esac
done
```

#### Home Assistant Automation Example

React to `workstation_presence` events in `ha/automations.yaml`:

```yaml
- alias: Workstation Presence Office Lighting
  trigger:
    - platform: event
      event_type: workstation_presence
      event_data:
        host: workstation
  action:
    - choose:
        - conditions:
            - condition: template
              value_template: >-
                {{ trigger.event.data.state in ['lock', 'sleep'] }}
          sequence:
            - action: light.turn_off
              target:
                entity_id: light.office
        - conditions:
            - condition: template
              value_template: >-
                {{ trigger.event.data.state in ['unlock', 'wake'] }}
          sequence:
            - action: light.turn_on
              target:
                entity_id: light.office
```

## Command Reference

| Task | Script | Raw `hass-cli` |
|---|---|---|
| `task ha:events` | `./scripts/debug-ha.sh events` | `hass-cli event watch` |
| `task ha:template` | `./scripts/debug-ha.sh template` | `hass-cli template` |
| `task ha:trigger` | `./scripts/debug-ha.sh trigger` | `hass-cli service call` |
| `task ha:integrations` | `./scripts/debug-ha.sh integrations` | `hass-cli integration list` |
| `task ha:hook` | `./scripts/hook-ha.sh` | `hass-cli state` / `hass-cli event fire` |

[1]: <https://github.com/home-assistant-ecosystem/home-assistant-cli>
[2]: <https://docs.astral.sh/uv/>
