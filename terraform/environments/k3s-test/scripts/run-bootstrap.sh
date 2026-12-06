#!/usr/bin/env bash
set -euo pipefail
: "${GITHUB_TOKEN:?Export a GitHub token with Contents read/write access before applying Terraform}"

ssh_args=(-i "$SSH_PRIVATE_KEY_PATH" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
scp "${ssh_args[@]}" "$BOOTSTRAP_SCRIPT" "root@$SERVER_IP:/root/ordreflow-bootstrap.sh"

# Terraform does not evaluate or store GITHUB_TOKEN. Pass it over SSH stdin
# for Flux's Git secret, not through cloud-init, a CLI argument, or state.
printf '%s\n' "$APP_HOST" "$ACME_EMAIL" "$FLUX_PATH" "$IMAGE_AUTOMATION" "$GITHUB_TOKEN" |
  ssh "${ssh_args[@]}" "root@$SERVER_IP" \
    'umask 077; bash /root/ordreflow-bootstrap.sh > /root/ordreflow-bootstrap.log 2>&1'
