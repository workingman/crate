# Session Notes
_Last updated: Mon Dec 7, 2026, 8:55 PM PST_

## Project Context
`crate` is a Docker-based personal Linux workstation image (Ubuntu 24.04, arm64) used as a persistent singleton dev sandbox. Ghostty on Mac connects to the container via `crate-connect`. The container mounts `~/docker-home` as `/home/crate` (persistent home) and `~/dev` as `/home/crate/dev`. Toolchain: wrangler, miniflare, glab, gh, terraform, vault, gcloud, cloudflared, flarectl, rclone, trivy, pandoc, opencode, claude-code, varlock, and (new) rustup + Playwright system libs.

Runtime is decoupled from the git repo: `~/dev/crate` is source, `~/.local/opt/crate` is deployed runtime, `~/.local/bin` holds entry points. Run `./scripts/deploy` after repo changes. Per AGENTS.md: repo is source of truth; hot-patches to the running container are temporary until the image is rebuilt. Agent can't run `sudo` or `rm -rf`; Geoff runs those.

## Current Status
Branch `fix/mcp-auth-regression`. Repo has been brought (mostly) into sync with the running container, but **nothing has been rebuilt or committed this session** (Geoff said "don't rebuild yet"). Uncommitted: `Dockerfile`, `README.md`, `scripts/crate-versions`, `scripts/mem-check`.

Earlier-session work (committed on branch, `748597c`): `oc()` wrapper does `exec opencode --auto`; the running container's `/etc/skel-devbox/bashrc.default` still lacks `--auto` (drift until rebuild). Not yet pushed past `11e9bab`/PR not opened.

## Completed This Session
- Confirmed `cloudflared` already in image + running container (no change needed).
- Added Rust to `Dockerfile`: `RUSTUP_HOME=/usr/local/rustup` baked in image, proxies in `/usr/local/cargo/bin`, **`CARGO_HOME` left at default `~/.cargo`** (persistent) so `config.toml` (private registry) and `cargo install`ed binaries survive container recreation. `libssl-dev` added in the same layer (needed to build `harness-proxy`). PATH: `/usr/local/cargo/bin` first, `~/.cargo/bin` after `~/.local/bin`.
- Drift audit (running container vs repo): `entrypoint.sh`, `xdg-open`, `profile.default`, `tui.json`, `glab-config.yml` identical; `bashrc.default` differs only by `--auto`; `mem-check` matches container but uncommitted; Playwright apt libs (installed by hand 2026-09-03) were missing from Dockerfile.
- Added Playwright/headless-Chromium system libs block (33 packages from `/var/log/apt/history.log`) to `Dockerfile`, placed after `varlock`, before user creation.
- README: added Rust and Playwright lines to Installed Tools.
- `scripts/crate-versions`: added rustup/rustc lines.
- Read the saved harnesses page (`tmp/Claude Code _ Harnesses.html`, text extract `tmp/cc.txt`) for enabling Claude Code at Cloudflare; analysed what's Cloudflare-specific vs home-Mac.
- Audited the repo for Cloudflare-specific vs neutral pieces and proposed a work/home split design (no implementation yet).

## Todo
- [ ] Hot-patch running container (Geoff must run, sudo): `sudo apt-get install -y --no-install-recommends libssl-dev` (needed to `cargo install harness-proxy`; Dockerfile already has it).
- [ ] Enable Claude Code via harness-proxy (per harnesses.cloudflare.dev/harnesses/claude-code): register crate SSH key (`~/.ssh/id_ed25519_crate.pub`) at gitlab.cfdata.org, `ssh-keyscan -H gitlab.cfdata.org >> ~/.ssh/known_hosts`, `cloudflared access login`, then `cargo install --locked --git ssh://git@gitlab.cfdata.org/cloudflare/devtools/ai/harness-proxy.git harness-proxy`. No systemd user session in container, so use `harness-proxy setup --claude-code` + `harness-proxy run` (foreground), not `--service`. Unknown whether proxy's browser sign-in needs a callback port (only 19876 and 8976 are mapped).
- [ ] Decide on crate work/home split. Recommended design: single image; `compose.yaml` neutral (`GITLAB_HOST` default `gitlab.com`), `compose.work.yaml` / optional `compose.home.yaml` overrides chosen via `COMPOSE_FILE` in `.env`; flavor hook in `entrypoint.sh` running `$HOME/.crate/flavor.d/*.sh` (work: seed `cf-glab-config.yml`, start `harness-proxy run` if present); separate persistent homes per flavor (`~/docker-home-work` vs `-home`). Multi-stage targets only if a heavy work/home-only package appears. Needs Geoff's answers (below).
- [ ] Commit the uncommitted repo changes on `fix/mcp-auth-regression` (ask first), then rebuild with `scripts/crate-build` when Geoff says go; verify post-recreation (`set` shows `oc` with `--auto`; `rustc --version`; Playwright libs; `harness-proxy` still present under `~/.cargo/bin`).
- [ ] Fix `scripts/crate-versions`: prints `kubectl`/`helm` which aren't installed (delete those lines or install the tools).
- [ ] Open PR `fix/mcp-auth-regression` → `main` only when Geoff says so.
- [ ] Optional guardrail: diff check so `/etc/skel-devbox/bashrc.default` can't silently diverge from the repo again.

## Key Decisions Made
| Decision | Rationale |
|---|---|
| Rust: toolchain in image (`/usr/local/rustup`), `CARGO_HOME` stays `~/.cargo` | `/home/crate` is a bind mount that shadows anything baked under it; but `~/.cargo/config.toml` and `cargo install`ed binaries (harness-proxy) must persist. Initial all-in-`/usr/local` layout rejected after reading the harness page. |
| Do NOT delete `~/.cargo` after rebuild (reverses earlier advice) | It now holds registry config and soon `harness-proxy`. Stale proxies in `~/.cargo/bin` are harmless (image proxies come first on PATH; same RUSTUP_HOME). |
| Playwright libs in image, browsers left in `~/.cache/ms-playwright` | Browsers persist in home; only OS libs/fonts/xvfb need to be in the image. |
| Work/home split mostly at runtime (compose overrides + entrypoint hook + separate homes), not image layers | Almost nothing in the image is Cloudflare-only (wrangler/cloudflared/flarectl are public tools; harness-proxy can't be baked in because it needs Access login). Image stages would be near-empty. |
| Not committing/rebuilding without being asked | Geoff: "don't rebuild yet". |

## Dead Ends / What Didn't Work
- `curl` to `harnesses.cloudflare.dev` from the container only returns the Cloudflare Access login page (66 KB HTML, `tmp/harness-cc.html`); Geoff saved the real page manually to `tmp/`.
- `docker` isn't available inside the container, so image/layer drift can only be inferred from file diffs, `/var/log/apt/history.log` and timestamps.
- Agent can't `sudo`, so `libssl-dev` hot patch is deferred to Geoff.

## Relevant Files
| File | Purpose |
|---|---|
| `Dockerfile` | Now includes Playwright libs block (after varlock) and Rust block (before npm volatile layer). |
| `README.md` | Installed Tools list updated (Rust, Playwright). |
| `scripts/crate-versions` | Version report; rustup/rustc added; has stale kubectl/helm lines. |
| `compose.yaml` | Has `GITLAB_HOST: gitlab.cfdata.org` hardcoded, fixed `container_name: crate`, ports 19876 and 8976. Candidate for neutral default + override files. |
| `cf-glab-config.yml` | Cloudflare corp overlay for glab + SSH; manual apply today. |
| `entrypoint.sh` | Seeds dotfiles/SSH/cron; candidate home for the flavor hook. |
| `tmp/cc.txt` | Plain-text extract of the Claude Code harness setup page. |
| `scripts/crate-build`, `scripts/crate-rebuild`, `scripts/deploy` | Cached build, no-cache build, deploy to `~/.local`. |

## Open Questions / Blockers
- Will work and home crate ever run on the same Mac? (Drives per-flavor container name, ports, `crate-connect`.)
- Do you want separate persistent homes per flavor (recommended)?
- Is anything home-only that would conflict with work (a third layer)?
- Does `harness-proxy` sign-in need a local callback port beyond 19876/8976?
- Waiting on Geoff to run `sudo apt-get install libssl-dev` in the container.

## Immediate Next Action
Have Geoff run `sudo apt-get install -y --no-install-recommends libssl-dev` in the container, then install `harness-proxy` via `cargo install` and set up Claude Code (foreground `harness-proxy run`).
