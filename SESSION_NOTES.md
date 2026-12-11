# Session Notes
_Last updated: Fri Dec 11, 2026, ~11:40 AM (UTC-7)_

## Project Context
`crate` is a Docker-based personal Linux workstation image (Ubuntu 24.04, arm64). It runs as one persistent container, used as a dev sandbox and as the host for AI coding agents (opencode, Claude Code). It runs on Colima/Lima on a Mac. Ghostty on the Mac connects via `crate-connect` (`docker exec -it crate bash -l`). The container mounts `~/docker-home` as `/home/crate` (persistent home; also the work/home "flavor" switch) and `~/dev` as `/home/crate/dev`.

Toolchain: wrangler, glab, gh, terraform, vault, gcloud (optional), cloudflared, flarectl, rclone, trivy, pandoc, opencode, claude-code, varlock, rustup, and the Playwright system libraries.

The runtime is decoupled from the repo. `~/dev/crate` is the source; `~/.local/opt/crate` is the deployed runtime; `~/.local/bin` holds the entry points. Run `./scripts/deploy` after repo changes. The repo is the source of truth, and hot-patches to the running container are temporary until the image is rebuilt. The agent can't run `sudo` or `rm -rf`; Geoff runs those.

## Current Status
**Two threads are in flight on branch `fix/mcp-auth-regression`** (pushed, head `6890074`, **not yet merged to `main`**; Geoff merges it himself via a GitHub compare URL, since the work Mac has no `gh`).

1. **Generic image + registry (from the last session):** one image for every machine. Work vs home differences live in `~/docker-home` plus the host `.env`. The image is not yet rebuilt or published. The plan is to build on the HOME Mac (no WARP), push to a private Docker Hub repo, and pull on the work Mac.
2. **Host integration for AI agents (this session):** spec written and checked in at `docs/host-integration-spec.md`. Nothing is implemented yet.

**Uncommitted in the working tree:** `README.md` and `compose.yaml` add fixed ports `8787-8789` (wrangler dev) and `5173` (vite). This is an interim fix. Revert it once host networking (spec section A) is proven. It only exists on the work Mac's checkout.

## Completed This Session
- Diagnosed why image paste fails. opencode's Linux Ctrl-V path runs `wl-paste -t image/png`, then `xclip -selection clipboard -t image/png -o`; neither exists in the container. Verified with `strings` on the opencode binary.
- Confirmed from inside the container:
  - `host.docker.internal` resolves to `192.168.5.2` (the Lima host gateway).
  - `TERM=xterm`, no `COLORTERM`, no `xterm-ghostty` terminfo.
  - `TZ` is unset (UTC).
  - No `SSH_AUTH_SOCK`.
  - tmux is installed.
- Explained the hostname mechanics: `network_mode: host` shares the UTS namespace, so the container takes the Colima VM hostname `colima`, and compose rejects `hostname:` with it.
- Wrote `docs/host-integration-spec.md`. It covers:
  - an inventory of 15 seams;
  - designs A-K: host networking, crate-bridge, clipboard shims, `/Users` path alias, OSC 52 copy-out, terminal fidelity, OSC 9 notifications, a tmux session option, clock skew, SSH agent forwarding, CDP to Mac Chrome;
  - the `crate-doctor` plan, a security summary, rollout order and open questions.
- Committed and pushed `6890074`.

## Todo
- [ ] **Immediate:** test the key assumption of the host-integration spec. Temporarily run a container with `network_mode: host` and a listener (`python3 -m http.server 4242 --bind 127.0.0.1`), then `curl 127.0.0.1:4242` on the Mac. Note the Colima VM type (`colima status`: vz or qemu).
- [ ] Host integration, in rollout order (see the spec):
  - [ ] **A:** host networking + `CRATE_NAME` in `PS1`; `VAULT_ADDR=http://127.0.0.1:8200`; drop `ports:`, `crate-net` and `hostname:`; remove the `--callback-host` wrapper; revert the uncommitted fixed-port diff.
  - [ ] **D:** `/Users/$MAC_USER/dev` symlink to `/home/crate/dev` in `entrypoint.sh`.
  - [ ] **B + C:** crate-bridge (Mac launchd agent, Python stdlib, loopback, bearer token at `~/docker-home/.crate/bridge-token`, verbs: health/open/clipboard-image/(clipboard-text)/(notify)), `wl-paste` + `xclip` shims, xdg-open goes through the bridge, `scripts/deploy` installs the plist.
  - [ ] **F, G, E:** pass `TERM`/`COLORTERM`/`TERM_PROGRAM` through `crate-connect` + Ghostty terminfo in the image; `crate-notify` (OSC 9) wired into opencode and Claude Code hooks; check whether OSC 52 copy-out works.
  - [ ] **I:** `crate-doctor` (checks every seam, including clock skew).
  - [ ] Optional: tmux sessions (H), Colima SSH agent (J), CDP to Chrome (K), `TZ` in `.env`, file-watch/performance measurements.
- [ ] Image/registry thread (still pending from the last session):
  - [ ] **Home Mac:** `git pull` (this branch, or `main` once merged), create `.env` (UID/GID), `./scripts/crate-rebuild`, then `docs/registry.md` Parts 1-2: private Docker Hub repo `crate`, `CRATE_REGISTRY_IMAGE`, `./scripts/crate-push`. The push/pull scripts are untested.
  - [ ] **Work Mac:** `docker login` (read-only token), `./scripts/crate-pull`, `./scripts/deploy`, `docker compose up -d --force-recreate`. Check `docker logs crate` for "installed corporate CA" and that `.env` has `GITLAB_HOST`.
  - [ ] After recreating, verify: `rustc --version`; `type oc` shows `exec opencode --auto`; Playwright libs present; `~/.cargo` intact; `gcloud --version`.
  - [ ] Later: move image hosting to the Cloudflare managed registry (notes in `docs/registry.md`).
  - [ ] Deferred: bootstrap/backup story for `~/docker-home`.
- [ ] Claude Code via harness-proxy:
  - register the crate SSH key at gitlab.cfdata.org;
  - `cloudflared access login`;
  - `cargo install --locked --git ssh://git@gitlab.cfdata.org/cloudflare/devtools/ai/harness-proxy.git harness-proxy`;
  - run `harness-proxy run` in the foreground (could become a start.d hook).
- [ ] Fix `scripts/crate-versions` (it prints kubectl/helm, which aren't installed).
- [ ] Confirm the PR is merged; check whether `workingman/crate` is public (the only corp content is in `work/`).
- [ ] Optional: CI (arm64) weekly rebuild + push.

## Key Decisions Made
| Decision | Rationale |
|---|---|
| Host networking (`network_mode: host`) for "any port" access and OAuth callbacks, not Cloudflare Tunnel | Lima auto-forwards every listening TCP port in the VM to Mac `127.0.0.1`, so the container's localhost becomes the Mac's localhost. A tunnel gives a public URL for one port and can't satisfy redirect URIs hardcoded to `127.0.0.1`; it stays a separate "share with a customer" recipe. Cost: lose `crate-net`/`hostname`, prompt shows `colima`, silent clashes with Mac ports, Colima-only. |
| Small Mac-side "crate-bridge" with an allow-list of verbs, not a generic command relay | Geoff accepts a light host helper. Agents run in `--auto`, so treat the container as untrusted: only http(s) `open`, clipboard **images only** (never text), optional notify/clipboard-write; loopback bind + token + reject requests with an `Origin` header. |
| Shim `wl-paste`/`xclip` in the image rather than patching agents | That's exactly what opencode already calls (and probably Claude Code too); zero agent changes. |
| `/Users/<mac-user>/dev` to `/home/crate/dev` symlink | Ghostty drag-and-drop pastes Mac paths; the alias makes them resolve. Replaces the `scrn` workflow. |
| Python stdlib (or Swift) for the bridge, no brew dependencies | Keeps the host footprint minimal. |
| (Earlier) One generic image; flavor = `~/docker-home` + `.env`; corp CA installed at start; `~/.crate/start.d` hooks; private Docker Hub; optional gcloud; Rust toolchain in the image with `CARGO_HOME=~/.cargo` | See git history and `docs/registry.md` for the rationale. |

## Dead Ends / What Didn't Work
- Running `strings` on the opencode binary without a tight grep dumps huge minified JS. Always grep narrowly with `-oE '.{0,80}pattern.{0,80}'`.
- Cloudflare Tunnel for local port routing: wrong tool (see Decisions).
- (Earlier) `curl` to `harnesses.cloudflare.dev` from the container returns only the Access login page. `docker` isn't available inside the container.

## Relevant Files
| File | Purpose |
|---|---|
| `docs/host-integration-spec.md` | **The spec for this thread**: seams, designs A-K, security, rollout order, open questions |
| `compose.yaml` | Ports/network/mounts; will change to `network_mode: host` under spec A (has the uncommitted fixed-port diff) |
| `crate-connect` | Mac entry point (`docker exec`); will pass TERM vars and optionally use tmux |
| `xdg-open` | Container shim that prints URLs; will call the bridge first |
| `entrypoint.sh` | CA install, dotfile seeding, start.d hooks; will add the `/Users` alias |
| `bashrc.default` | Has the `wrangler login --callback-host` wrapper (to remove under A) and the PS1 to change |
| `Dockerfile` | Generic image; will add the shims and Ghostty terminfo |
| `scripts/deploy` | Deploys runtime to `~/.local`; will install the bridge and its launchd plist |
| `docs/registry.md` | Image publish/pull guide (home machine) |
| `~/dev/vault/compose.yaml` | Vault publishes `127.0.0.1:8200`; reachable under host networking |

## Open Questions / Blockers
- Does Lima forward ports from a `network_mode: host` container on Geoff's VM type (vz vs qemu)? Everything in spec A depends on this.
- What exact clipboard command does Claude Code use on Linux? Does it need `xclip -t TARGETS`?
- Is `/usr/bin/python3` available on both Macs without the Command Line Tools? If not, write the bridge in Swift.
- Does opencode copy-out fall back to OSC 52 when `wl-copy` is absent, and does Ghostty honour it over `docker exec`?
- Does Colima resync the VM clock after Mac sleep?
- Do the untested `crate-push`/`crate-pull` scripts work? Does harness-proxy sign-in need extra callback ports? (Host networking would make the second question moot.)

## Immediate Next Action
On a Mac, test whether a `network_mode: host` container's `127.0.0.1` listener is reachable at the Mac's `127.0.0.1` (spec section A verification), then implement A.
