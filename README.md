# crate

Personal Linux workstation container. Ubuntu 24.04 base with a curated set of dev tools baked in.

## Architecture

crate runs as a **persistent singleton**: one long-lived container, started at Mac login via launchd.
Each Ghostty window attaches to it with `docker exec` (via the `crate-connect` script). Multiple windows share
the same container — no port conflicts, no ephemeral containers, no tmux required.

Three independent `launchd` LaunchAgents make up the full boot chain — none of them run inside any
container; they're host-side triggers that call `docker compose up -d` on your behalf:

```
Mac login
  → colima start                                      (com.groutledge.colima.plist)
  → launchd starts crate container (docker compose up -d)   (com.groutledge.crate.plist)
  → launchd starts vault container (docker compose up -d)   (see ~/dev/vault)
  → Ghostty window 1:  crate-connect  →  docker exec -it crate bash -l
  → Ghostty window 2:  crate-connect  →  docker exec -it crate bash -l
  → Ghostty window N:  crate-connect  →  docker exec -it crate bash -l
```

launchd gives no ordering guarantee between separate agents, so crate's (and vault's) agent doesn't
assume Colima already finished starting — it polls `docker info` until the daemon responds, which
works regardless of firing order.

Ports `8976` (wrangler) and `19876` (opencode MCP) are bound once at container start. All windows
share them with no conflicts.

---

## First-time Setup

### 0. Create the shared network (one-time, idempotent)

```bash
docker network create crate-net
```

Shared with the separate [`vault`](../vault/README.md) container so crate can
reach it at `http://vault:8200` by container name. Safe to re-run — both this
container's launchd job and vault's own also create it idempotently at login,
so after today you never have to think about this again. Skip this if you're
not setting up Vault.

### 1. Build the image

```bash
# Incremental build:
./scripts/crate-build

# Full no-cache rebuild:
./scripts/crate-rebuild
```

The image is generic: no corp CA and no work config is baked in. Per-machine "flavor" (corp CA, startup
hooks) lives in the persistent home — see "Per-machine flavor" and "Corporate CA / TLS inspection" below.
Build on a network without TLS interception, or skip building and pull the prebuilt image — see "Registry".

Optional build arg (set in `.env`): `WITH_GCLOUD=0` skips google-cloud-cli (~1 GB).

> **Never run `docker build` directly.** The scripts pass the correct build args (UID, GID, USERNAME=crate).
> Running `docker build` by hand risks leaking shell env vars like `$USERNAME` as build args, producing a broken image.

### 2. Deploy runtime artifacts + install the launchd agents

```bash
./scripts/deploy
```

This decouples the runtime from the git repo (see AGENTS.md "Source vs. Runtime"). It copies the
entry points (`crate-connect`, `docker-bin`, `colima-bin`) into `~/.local/bin`, the runtime config
(`compose.yaml`, `.env`) into `~/.local/opt/crate`, stamps the deployed git SHA, and installs +
reloads **two** launchd agents: `com.groutledge.colima` (starts Colima itself) and
`com.groutledge.crate` (starts the crate container). Both fire at every login; the container's
`restart: unless-stopped` policy keeps it alive between logins, and `colima start` is a fast no-op
if Colima's already running.

**Re-run `./scripts/deploy` after any change you want reflected at runtime** — services never read
the repo directly.

### 3. Configure Ghostty

```bash
bash setup-ghostty.sh
```

This writes `~/.config/ghostty/config` pointing at `~/.local/bin/crate-connect` (the deployed entry
point). Each new Ghostty window runs it, which does `docker exec -it crate bash -l`. Open Ghostty
and you should land at `crate@crate:~$`.

---

## Daily Use

| Action | Command |
|---|---|
| Open a new terminal in crate | Open a new Ghostty window — `crate-connect` runs automatically |
| Start container manually | `docker compose up -d` (from `~/dev/crate`) |
| Stop container | `docker compose down` |
| Restart container | `docker compose restart` |
| Rebuild image | `./scripts/crate-rebuild` then `docker compose up -d` |
| Push repo changes to runtime | `./scripts/deploy` |

Home directory is persisted via `~/docker-home` volume mount. `~/dev` is mounted at `/home/crate/dev`.

> **Note:** Build via `./scripts/crate-build` / `crate-rebuild` (thin wrappers over `docker compose build`).
> They pick up build args (`UID`, `GID`, `WITH_GCLOUD`) from `.env`. `USERNAME` is pinned in
> `compose.yaml`, so there's no risk of leaking shell env vars as build args.

---

## Vault (secrets)

A separate singleton container, [`~/dev/vault`](../vault/README.md), runs
HashiCorp Vault on the same Colima foundation, reachable from inside crate at
`http://vault:8200` (already set as `VAULT_ADDR` in this container's env) via
the shared `crate-net` Docker network. Backs Varlock and anything else that
wants secrets instead of plaintext `.env` files. See that repo's README for
setup, security model, and daily use.

---

## Headless Auth (no browser in the container)

The container has no browser. Two approaches depending on the tool:

### OAuth callback ports (browser flow works natively)

Some tools start a local HTTP server to receive the OAuth callback. The following ports are published
to Mac loopback (`127.0.0.1` only — not exposed on the LAN), so the browser flow works transparently
from your Mac.

> **Docker port-forwarding limitation (runtime-agnostic):** Published-port traffic reaches the
> container via its external interface, so it only hits listeners bound to `0.0.0.0` inside the
> container — not `127.0.0.1` or `::1`. A loopback-bound listener accepts the TCP handshake but
> drops the data (`ERR_EMPTY_RESPONSE` / connection reset). Verified on Colima. The default shell
> config wraps `wrangler login` so it binds to `0.0.0.0` automatically.

| Tool | Port | Notes |
|---|---|---|
| `opencode` MCP auth | 19876 | Just run `opencode mcp auth` — browser flow works |
| `wrangler login` | 8976 | Just run `wrangler login` — the shell wrapper adds `--callback-host 0.0.0.0` automatically |

### Headless / device-flow mode

For tools that don't use a local callback server:

| Tool | Headless flag | Notes |
|---|---|---|
| `gcloud auth login` | `--no-launch-browser` | Prints a URL → open in Mac browser → paste auth code back |
| `gh auth login` | *(interactive)* | Choose "Login with a web browser" — prints a one-time code |
| `terraform login` | *(no flag needed)* | Already uses device flow; prints URL + code |

### Corporate CA / TLS inspection

If you're behind a TLS-intercepting proxy (Cloudflare WARP, Zscaler, etc.), the corp CA must be in the
container's trust store or `curl`/`wrangler`/`git` fail with `self-signed certificate in certificate chain`.

The CA is **not** in the image. Put the PEM at `~/docker-home/.corp-ca.pem` (export from Keychain Access:
search "Cloudflare for Teams ECC Certificate Authority" → Export as .pem). `entrypoint.sh` installs it into the
system trust store on every container start (a no-op if unchanged), so rotating the cert is just: replace
the file and `docker compose restart`. `./scripts/crate-check-ca` validates the PEM first. Node trusts it via
`NODE_EXTRA_CA_CERTS` (points at the system bundle). Tools that ignore the system store (e.g. Python
`requests`) may need `REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt`.

---

## Per-machine flavor (work vs home)

One generic image everywhere; the flavor is data in the persistent home (`~/docker-home`) plus a few
host-side `.env` values:

| Where | What |
|---|---|
| `~/docker-home/.corp-ca.pem` | Corp CA, installed at every start (work machines only) |
| `~/docker-home/.crate/start.d/*.sh` | Startup hooks, run in sorted order on every container start. Must be idempotent; a failure warns but doesn't block. |
| host `.env` `GITLAB_HOST` | glab host (default `gitlab.com`; work: `gitlab.cfdata.org`) |
| host `.env` `CRATE_IMAGE` | image to run (default `crate:latest`) |

`work/` holds the Cloudflare-corp pieces (`10-cloudflare-corp.sh` hook). Nothing in it is baked into the image;
it can move to its own private repo without touching anything else.

> **TODO:** `~/docker-home` is hand-assembled, unversioned state with no bootstrap or backup. Automate
> creating it on a fresh machine and decide how to protect it. See `docs/registry.md` (TODO section).

---

## Registry (build once at home, pull on work)

Build the image on an un-intercepted machine and publish it to a **private Docker Hub repo**
(`scripts/crate-push`); other machines pull it (`scripts/crate-pull`) instead of building. Set
`CRATE_REGISTRY_IMAGE=<dockerhub-user>/crate` in `.env`. Full instructions are in
[`docs/registry.md`](docs/registry.md). Keep the repo private: the image bundles claude-code, which is
proprietary. The scripts are untested as of this writing. Moving to the Cloudflare managed registry later is
a tracked TODO (same doc).

---

## Installed Tools

- **Node.js LTS** + npm
- **Wrangler** (Cloudflare Workers CLI)
- **Miniflare** (local Cloudflare Workers runtime — offline dev and demos)
- **flarectl** (Cloudflare CLI — quick DNS/zone/account ops)
- **GitHub CLI** (`gh`)
- **Terraform**
- **Vault CLI** (talks to the separate `vault` container — see "Vault" above)
- **varlock** (AI-safe env/secrets manager)
- **cloudflared** (Cloudflare Tunnel client)
- **Rust** (`rustup` + stable toolchain, minimal profile; toolchain in `/usr/local/rustup`; `~/.cargo` stays in the persistent home for config and `cargo install`ed binaries)
- **rclone** (cloud storage CLI — native R2, GCS, S3 support)
- **trivy** (vulnerability scanner — npm deps, container images, IaC, secrets)
- **gcloud** (Google Cloud CLI; optional, `WITH_GCLOUD=0` to skip)
- **Playwright system libs** (headless Chromium deps + fonts + `xvfb`; browsers cache in `~/.cache/ms-playwright`)
- **claude-code** + **opencode-ai**
- **yq** (Mike Farah's YAML processor)
- Standard utilities: `git`, `vim`, `tmux`, `htop`, `jq`, `ripgrep`, `fzf`, `tree`, and friends
