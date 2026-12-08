#!/usr/bin/env bash
# 10-cloudflare-corp.sh -- Cloudflare corp flavor for crate.
#
# Install by copying into the persistent home (NOT baked into the image):
#     mkdir -p ~/.crate/start.d && cp 10-cloudflare-corp.sh ~/.crate/start.d/
# entrypoint.sh runs ~/.crate/start.d/*.sh on every container start, so this
# is idempotent: the one-time work is guarded by a sentinel. Self-contained on
# purpose (no references to the repo) so it can move to a private repo later.
#
# Also expected on a work machine (not handled here):
#   * ~/.corp-ca.pem            -- WARP CA, installed by entrypoint.sh at start
#   * GITLAB_HOST=gitlab.cfdata.org in the host-side crate .env (compose passes it in)
#
# After the first run, register the crate SSH key by hand (can't be automated):
#     https://gitlab.cfdata.org/-/profile/keys    (public key: ~/.ssh/id_ed25519_crate.pub)
set -euo pipefail

SENTINEL="$HOME/.crate/.cloudflare-corp-applied"
[ -f "$SENTINEL" ] && exit 0

# glab: point at the corp GitLab (overwrites the generic gitlab.com seed).
mkdir -p "$HOME/.config/glab-cli"
cat > "$HOME/.config/glab-cli/config.yml" <<'YAML'
git_protocol: ssh
host: gitlab.cfdata.org
hosts:
  gitlab.cfdata.org:
    api_protocol: https
    git_protocol: ssh
YAML
chmod 600 "$HOME/.config/glab-cli/config.yml"

# ssh: pre-trust the corp host (entrypoint already sets `Host *` to the crate key).
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
ssh-keyscan -H gitlab.cfdata.org >> "$HOME/.ssh/known_hosts" 2>/dev/null || true
chmod 600 "$HOME/.ssh/known_hosts" 2>/dev/null || true

mkdir -p "$HOME/.crate"
touch "$SENTINEL"
echo "crate[cloudflare-corp]: applied. Register ~/.ssh/id_ed25519_crate.pub at https://gitlab.cfdata.org/-/profile/keys"
