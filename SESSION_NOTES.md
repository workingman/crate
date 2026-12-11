# Session Notes
_Last updated: Mon Dec 7, 2026, ~11:30 PM PST_

## Project Context
`crate` is a Docker-based personal Linux workstation image (Ubuntu 24.04, arm64) used as a persistent singleton dev sandbox. Ghostty on Mac connects to the container via `crate-connect`. The container mounts `~/docker-home` as `/home/crate` (persistent home) and `~/dev` as `/home/crate/dev`. Toolchain: wrangler, miniflare, glab, gh, terraform, vault, gcloud, cloudflared, flarectl, rclone, trivy, pandoc, opencode, claude-code, varlock, and (new) rustup + Playwright system libs.

Runtime is decoupled from the git repo: `~/dev/crate` is source, `~/.local/opt/crate` is deployed runtime, `~/.local/bin` holds entry points. Run `./scripts/deploy` after repo changes. Per AGENTS.md: repo is source of truth; hot-patches to the running container are temporary until the image is rebuilt. Agent can't run `sudo` or `rm -rf`; Geoff runs those.

## Current Status
Branch `fix/mcp-auth-regression` is **pushed** (head `ea6a95c`) and Geoff is merging the PR to `main` himself (no `gh` on the work Mac; PR opened via the GitHub compare URL). The image has **not been rebuilt or published yet**. This session redesigned the image as **one generic image everywhere**; work vs home "flavor" is data in the persistent home (`~/docker-home`) plus host `.env`. Geoff will pull the repo on his HOME Mac, build there (no WARP), push to a registry, and pull on the work Mac. Future crate development moves to the home machine.

## Completed This Session
- Rust moved above the `ARG UID/GID/USERNAME` block (cache stability; `chmod -R a+rwX` instead of `chown`). Playwright libs + Rust added to image.
- Corp CA **removed from the build** (`CORP_CA_B64` gone). `entrypoint.sh` now installs `~/.corp-ca.pem` into the trust store on every container start (first thing, before any network call).
- `entrypoint.sh` runs `~/.crate/start.d/*.sh` hooks (sorted, every start, idempotent, non-fatal) -- the "flavor" mechanism.
- gcloud is optional: `--build-arg WITH_GCLOUD=0` (compose passes `${WITH_GCLOUD:-1}`).
- `compose.yaml`: `GITLAB_HOST: ${GITLAB_HOST:-gitlab.com}` (was hardcoded cfdata), `image: ${CRATE_IMAGE:-crate:latest}`.
- `cf-glab-config.yml` replaced by `work/10-cloudflare-corp.sh` (self-contained startup hook). `work/` is the only corp-specific dir and can be split into a private repo.
- New `scripts/crate-push` / `scripts/crate-pull` (private **Docker Hub** repo via `CRATE_REGISTRY_IMAGE`; **untested**) and `docs/registry.md` (step-by-step for the home machine).
- `.gitignore`/`.dockerignore` fixed (`tmp/`, `.locks/`, `.env.*`).
- Local (gitignored) `.env` on the WORK Mac: dropped `CORP_CA_B64` (verified identical to `~/docker-home/.corp-ca.pem`), added `GITLAB_HOST=gitlab.cfdata.org`.

## Todo
- [ ] **New thread: host integration for AI agents** -- spec in `docs/host-integration-spec.md` (host networking for any-port/OAuth, crate-bridge on the Mac for `open` + clipboard images, `wl-paste`/`xclip` shims, `/Users` path alias, terminal/notifications/clock-skew seams). First step: verify Lima forwards ports from a `network_mode: host` container.
- [ ] **Home machine:** follow `docs/registry.md` Parts 1-2: create private Docker Hub repo `crate`, set `CRATE_REGISTRY_IMAGE` in `.env`, `./scripts/crate-rebuild`, `./scripts/crate-push`. Verify/fix the untested push/pull scripts.
- [ ] **TODO (later): move image hosting to the Cloudflare managed registry** (short-lived creds, dogfooding). Research notes + open questions are in `docs/registry.md` TODO section.
- [ ] **Work Mac:** `docker login` (read-only token), `./scripts/crate-pull` (or build locally with WARP off), `./scripts/deploy`, `docker compose up -d --force-recreate`. Check `docker logs crate` for "installed corporate CA" and that `GITLAB_HOST` is set in `.env`. Work `~/docker-home` already has the CA + glab/ssh config, so the hook is not needed there.
- [ ] **TODO (deferred): automate/document creation + protection of `~/docker-home`** (bootstrap script for a fresh machine; backup story). Current one is fine; back it up by hand before big changes.
- [ ] Post-recreate verification: `rustc --version`; `type oc` shows `exec opencode --auto`; Playwright libs present; `~/.cargo` intact; `gcloud --version` (if WITH_GCLOUD=1).
- [ ] Enable Claude Code via harness-proxy (see earlier notes: register crate SSH key at gitlab.cfdata.org, `cloudflared access login`, `cargo install --locked --git ssh://git@gitlab.cfdata.org/cloudflare/devtools/ai/harness-proxy.git harness-proxy`; no systemd user session, so `harness-proxy run` foreground; could become a start.d hook). `libssl-dev` is now in the image.
- [ ] Fix `scripts/crate-versions`: prints `kubectl`/`helm` which aren't installed.
- [ ] Confirm the PR merged and the home Mac is on `main`. Check whether `workingman/crate` is public; the only corp-flavored content is `work/` (hostnames only). Optionally `brew install gh` for next time.
- [ ] Optional: CI (arm64 runner) to rebuild + push weekly; guardrail diff for `/etc/skel-devbox/bashrc.default`.

## Key Decisions Made
| Decision | Rationale |
|---|---|
| One generic image; flavor = `~/docker-home` contents + host `.env` | Almost nothing in the image was Cloudflare-only (wrangler/cloudflared/flarectl/terraform CF provider are public and wanted at home too). A separate work image/Dockerfile would hold one cert and a few files. `/home/crate` is already a bind mount, so it is the natural flavor switch. |
| Corp CA installed at container start, not build | Image builds anywhere (home Mac, CI) and can be published. CA rotation = replace `~/.corp-ca.pem` + restart. Also fixes drift: compose claimed the entrypoint did this but it didn't. |
| Generic `~/.crate/start.d` hook instead of work/home logic in the entrypoint | Flavors without image variants; work stuff lives in `work/`, splittable into its own repo. Geoff's work machine will just back up `~/docker-home` and never need the hook again. |
| Build on home Mac, publish to a PRIVATE Docker Hub repo | Avoids WARP TLS issues at build; work Mac only pulls. Chosen over the Cloudflare registry for simplicity (that one is per-account, size/cross-account pull unverified) -- Cloudflare registry is a tracked TODO. Must stay private: image bundles proprietary claude-code. Costs one read-only static token on the work Mac (Keychain-stored). |
| gcloud optional via build arg | Geoff wants it, but it's ~1 GB. |
| Rust: toolchain in image (`/usr/local/rustup`), `CARGO_HOME` stays `~/.cargo` | `~/.cargo/config.toml` (private registry) and `cargo install`ed binaries (harness-proxy) must persist across container recreation. |
| Rust block above user ARGs, `chmod -R a+rwX` | A UID change no longer busts Rust/npm layers; single-user box so world-writable toolchain is acceptable. |
| Playwright libs in image, browsers in `~/.cache/ms-playwright` | Only OS libs belong in the image. |

## Dead Ends / What Didn't Work
- `curl` to `harnesses.cloudflare.dev` from the container only returns the Access login page; the real page was saved manually to `tmp/` (gitignored).
- `docker` isn't available inside the container; image drift can only be inferred from file diffs/apt history. (Note: some sessions run on the Mac directly, not in the container -- the dir is shared.)
- No record found in the OpenCode DB of an earlier "base image + work Dockerfile" discussion; superseded by the single-image + home-mount design above.

## Relevant Files
| File | Purpose |
|---|---|
| `Dockerfile` | Generic image. Order: apt, yq, Node, gh, glab, terraform/vault, gcloud (optional), cloudflared, rclone, trivy, flarectl, wrangler, varlock, Playwright libs, Rust, user, npm volatile, COPYs. |
| `entrypoint.sh` | Installs corp CA, seeds dotfiles/SSH/cron, runs `~/.crate/start.d` hooks. |
| `compose.yaml` | Mounts `~/docker-home` -> `/home/crate`, `~/dev` -> `/home/crate/dev`; ports 19876, 8976; `GITLAB_HOST`/`CRATE_IMAGE`/`WITH_GCLOUD` from `.env`. |
| `work/` | Cloudflare-corp-only bits (startup hook). |
| `docs/registry.md` | How to publish/pull the image; written for the Claude on the home machine. |
| `scripts/crate-build`, `crate-rebuild`, `crate-push`, `crate-pull`, `deploy`, `crate-check-ca` | Build, no-cache build, registry push/pull, deploy to `~/.local`, validate corp CA PEM. |

## Open Questions / Blockers
- Do the untested `crate-push`/`crate-pull` scripts work as written? (See `docs/registry.md`.)
- Does `harness-proxy` sign-in need a callback port beyond 19876/8976?

## Immediate Next Action
On the home Mac: `git pull`, create `.env` (UID/GID), `./scripts/crate-rebuild`, then work through `docs/registry.md`.
