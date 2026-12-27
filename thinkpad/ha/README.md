# Home Assistant

## Configuration Repository

Home Assistant YAML configuration (`configuration.yaml`, `automations.yaml`, `scripts.yaml`, `scenes.yaml`, etc.) is maintained in a separate repository:

- **Config repo:** <https://github.com/lr101/ha-config>

Deploying the `thinkpad-ha` stack via Komodo (`deploy-thinkpad-ha`) runs [`sync-config.sh`](sync-config.sh):
1. Pulls `lr101/ha-config` into `./ha-config` (gitignored).
2. Syncs tracked YAML files into `./config/` while preserving local runtime state (`secrets.yaml`, `.storage/`, `custom_components/`, etc.).
3. Validates the configuration inside the `homeassistant` container via `hass --script check_config --config /config` and rolls back automatically on failure.
4. Restarts only the `homeassistant` container (leaving `mariadb` untouched) when config files changed.

## Secrets

Host-side secrets stay only on ThinkPad in `config/secrets.yaml` (never committed to Git). Search `lr101/ha-config` for `!secret <value>` to see required keys.
