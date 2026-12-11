# Spec: Seamless host integration for AI coding agents

_Status: draft, not yet implemented. Started 2026-12-11._

## Goal

Running opencode, Claude Code, or a similar agent inside `crate` should feel the same as running it natively on the Mac. Browser logins should just open, Ctrl-V should paste screenshots, dev servers should show up on `127.0.0.1`, and notifications should reach the Mac.

## Constraints

- **Keep the host footprint minimal.** The Mac already needs Colima, Ghostty, launchd agents and `~/.local`. We may add one small helper app, the **crate-bridge**, as long as it uses only the Python standard library and `osascript` (no Homebrew packages) and is installed by `scripts/deploy`.
- **Keep the container generic.** Shims ship in the image. Per-machine settings go in `~/docker-home` or `.env`.
- **Fail soft.** If the bridge is down, every shim falls back to today's behaviour: print the URL, or report an empty clipboard.
- **Least privilege.** Treat the container as untrusted, because agents run in `--auto` mode. The bridge exposes a small allow-list of verbs, never arbitrary commands.

## Seam inventory

| # | Seam | Today | Proposed fix | Priority |
|---|---|---|---|---|
| 1 | Browser auth (OAuth loopback callbacks) | `xdg-open` prints the URL; fixed `ports:` list; `--callback-host 0.0.0.0` wrappers | Bridge `open` verb + host networking (A, B) | P0 |
| 2 | Arbitrary dev-server ports | Fixed ports 8787-8789 and 5173; servers must bind `0.0.0.0` | `network_mode: host` (A) | P0 |
| 3 | Image paste (Ctrl-V) | Broken: opencode calls `wl-paste`, then `xclip`, and neither exists | Bridge `clipboard-image` verb + `wl-paste`/`xclip` shims (C) | P0 |
| 4 | Drag and drop / pasted Mac paths | `/Users/groutledge/dev/...` doesn't exist in the container | Path-alias symlink (D) | P0 |
| 5 | Copy text out to the Mac clipboard | Unverified; agents fall back to OSC 52 when no `wl-copy` exists | Check that Ghostty honours OSC 52 writes over `docker exec`; otherwise add a `wl-copy` shim backed by the bridge (E) | P1 |
| 6 | Terminal fidelity | `TERM=xterm` (`docker exec` default), no `COLORTERM`, no `xterm-ghostty` terminfo | Pass `TERM`/`COLORTERM`/`TERM_PROGRAM` through `crate-connect`; install Ghostty terminfo in the image (F) | P1 |
| 7 | "Agent finished" notifications | None | OSC 9 / OSC 777 escape codes (Ghostty supports both); optional bridge `notify` verb (G) | P1 |
| 8 | Session survival | Closing a Ghostty window kills the agent; container restarts kill everything | Optional tmux-backed `crate-connect --session NAME` (H) | P2 |
| 9 | Clock drift after Mac sleep | Unverified; Colima VMs can drift, which breaks TLS, JWT and OAuth with confusing errors | Detect skew in `crate-doctor`; document the fix (I) | P1 |
| 10 | Time zone | Container is UTC; Geoff is UTC-7 | `TZ` in `.env`, passed through compose (fixed offset; see AGENTS.md) | P2 |
| 11 | SSH / git credentials | Keys live in `~/docker-home/.ssh`; no agent; Mac Keychain unreachable | Optional: Colima `--ssh-agent` forwarding, so keys and Touch ID stay on the Mac (J) | P2 |
| 12 | Opening files and folders on the Mac | Cmd-clicking a container path in Ghostty does nothing | Bridge `open` accepts paths under `/home/crate/dev` and maps them to the Mac path (Finder or editor) | P2 |
| 13 | Driving a real, logged-in browser | Playwright is headless in the container, so it has no SSO session | Optional: connect to Mac Chrome over CDP at `host.docker.internal:9222` (K) | P3 |
| 14 | File watching and bind-mount performance | Unverified: inotify across the virtiofs mount, and `node_modules` speed | Measure; document Colima `mountInotify` and keep `node_modules` on a named volume if needed | P3 |
| 15 | Hostname / prompt | `crate`; becomes `colima` under host networking | `CRATE_NAME` env var used in `PS1` | P0 (with A) |

## Design

### A. Host networking (seams 1, 2, 15)

Change `compose.yaml` to `network_mode: host` and drop `ports:`, `networks: crate-net` and `hostname:`.

- **Why it works:** Lima (under Colima) forwards every TCP port listening in the VM to the Mac's `127.0.0.1`. The container shares the VM's network, so anything it listens on, including `localhost`, shows up on the Mac.
- **Vault:** it already publishes `127.0.0.1:8200` in the VM, so set `VAULT_ADDR=http://127.0.0.1:8200`. `crate-net` stays only if Vault needs it for anything else.
- **What we can delete:** the `wrangler login --callback-host` wrapper, the `"dev": {"ip": "0.0.0.0"}` advice, and the README port table.
- **Hostname:** under host networking the container takes the VM's hostname (`colima`), because Docker shares the UTS namespace too. Set `CRATE_NAME=crate` in compose and use `${CRATE_NAME:-\h}` in `PS1`.
- **Risks:**
  - If a Mac process already holds a port, the forward fails silently. `crate-doctor` should report that.
  - The `vz` and `qemu` VM types may forward differently. Verify on both.
  - This ties us to Colima/Lima. Docker Desktop's host networking behaves differently.
- **Rejected:** Cloudflare Tunnel. It gives a public URL for one port, and OAuth redirect URIs hardcoded to `127.0.0.1` can't use it. It remains the right tool for sharing a dev server with a customer, and can be documented as a separate recipe.
- **Verification:**
  1. Inside the container: `python3 -m http.server 4242 --bind 127.0.0.1`. On the Mac: `curl 127.0.0.1:4242`.
  2. Run `opencode mcp auth`, `wrangler login` with no flags, and `gh auth login --web` end to end.

### B. crate-bridge (seams 1, 3, 5, 7, 12)

A small HTTP server on the Mac, run as a launchd agent (`com.groutledge.crate-bridge.plist`) and deployed to `~/.local/opt/crate/bridge/` by `scripts/deploy`.

- **Binding:** Mac `127.0.0.1:<CRATE_BRIDGE_PORT>` (default 7979, to be confirmed). Lima maps `host.docker.internal` (192.168.5.2) to the Mac's loopback, so the container can reach it without exposing anything to the LAN.
- **Auth:** on first start the bridge writes a random token to `~/docker-home/.crate/bridge-token` with mode 0600. That file is visible in the container as `~/.crate/bridge-token`, and shims send it as a `Bearer` header. This keeps other local Mac processes and web pages (DNS rebinding) out. The bridge also rejects requests that carry an `Origin` header.
- **Verbs (the complete allow-list):**

| Verb | Request | Behaviour |
|---|---|---|
| `GET /v1/health` | none | Returns the bridge version |
| `POST /v1/open` | `{"target": "<url or path>"}` | `http(s)` URLs: `open <url>`. Paths: only under `/home/crate/dev/`, rewritten to the Mac path, then `open -R` or `open`. Everything else (`file:`, `javascript:`, custom schemes) gets 403. |
| `GET /v1/clipboard/image` | none | PNG from the clipboard via `osascript` (`the clipboard as «class PNGf»`), or 204 if the clipboard holds no image. **Images only. The bridge never returns clipboard text.** |
| `POST /v1/clipboard/text` | text body, up to 1 MB | Sets the Mac clipboard (`pbcopy`). Only needed if OSC 52 turns out to be unreliable (E). |
| `POST /v1/notify` | `{"title","body"}` | `osascript display notification`. Optional; OSC 9 may be enough. |

- **Rate limit:** at most 1 `open` per second, to stop a misbehaving agent from spamming browser tabs.
- **Logging:** one line per request to `~/Library/Logs/crate-bridge.log` (verb, decision, truncated target). Never log clipboard contents.
- **Implementation:** a single-file Python 3 script using the standard library only. Use `/usr/bin/python3` (Command Line Tools), or rewrite as a ~100-line Swift binary if we don't want to depend on the CLT.

### C. Clipboard image shims (seam 3)

These go in the image under `/usr/local/bin/`.

- `wl-paste`: handles `-t image/png` (and `--list-types`, which reports `image/png` when the bridge returns 200). It runs `curl -fsS --max-time 3` against `/v1/clipboard/image` and writes the PNG to stdout. With no image, or no bridge, it exits 1 with empty output, which is how opencode expects "nothing to paste" to look.
- `xclip`: handles `-selection clipboard -t image/png -o` and `-t TARGETS -o`. Claude Code is believed to use the `xclip` path on Linux; **to be verified**.
- Text reads (`wl-paste` with no `-t`): exit 1. Text paste already works through Ghostty's Cmd-V into the terminal, so the bridge doesn't need to provide it.
- **Verification:** take a screenshot to the clipboard (Cmd-Ctrl-Shift-4), then press Ctrl-V in opencode; an image attachment should appear. Repeat in Claude Code.

### D. Mac path alias (seam 4)

`entrypoint.sh` creates `/Users/<mac-user>/dev` as a symlink to `/home/crate/dev`, taking `<mac-user>` from `.env` `MAC_USER`. Dragging a file into Ghostty pastes its Mac path, and the agent can then open it, which covers dropped screenshots from `~/dev/screenshots`. `/Users` is container-local, so this is recreated on every start (idempotent).

### E. Text copy-out (seam 5)

- First, test it: in opencode, copy a message, then paste on the Mac.
- Ghostty supports OSC 52 writes (`clipboard-write = allow` is the default).
- If an agent prefers `wl-copy`/`xclip -i` when they exist, a shim that we install would win over OSC 52. So either don't ship a `wl-copy` shim, or make it forward to `/v1/clipboard/text`.

### F. Terminal fidelity (seam 6)

- `crate-connect` passes `-e TERM -e COLORTERM -e TERM_PROGRAM -e TERM_PROGRAM_VERSION` to `docker exec`.
- The image installs the `xterm-ghostty` terminfo, generated from Ghostty's `infocmp -x` output and committed as `terminfo/xterm-ghostty.src`, then compiled with `tic -x` at build time. Without it, setting `TERM=xterm-ghostty` would break curses apps.

### G. Notifications (seam 7)

- Ghostty shows OSC 9 (`\e]9;msg\a`) and OSC 777 as macOS notifications, and these pass through `docker exec` untouched.
- Add a `crate-notify "msg"` helper. Wire it into opencode (plugin or `session.idle` event) and Claude Code (`Notification`/`Stop` hooks).
- No bridge is needed unless the terminal isn't attached.

### H. Session survival (seam 8, optional)

- `crate-connect --session NAME` runs `tmux new -A -s NAME`, so a closed window can be reattached.
- Keep plain `crate-connect` as the default.
- Container restarts still kill sessions. Accept that.

### I. Clock skew (seam 9)

- `crate-doctor` compares container `date +%s` with the bridge's `/v1/health` timestamp and warns above 5 s.
- Fix: `colima ssh -- sudo hwclock -s` or restart Colima. Verify whether recent Colima/vz already resyncs after wake.

### J. SSH agent (seam 11, optional)

- `colima start --ssh-agent` exposes the Mac agent in the VM. Mount the socket into the container and set `SSH_AUTH_SOCK`.
- Benefit: keys (and 1Password/Secretive Touch ID prompts) stay on the Mac.
- Trade-off: an `--auto` agent can then use your keys, which matches today's risk with `~/.ssh` mounted.

### K. Logged-in browser via CDP (seam 13, optional)

- Run Mac Chrome with `--remote-debugging-port=9222` on a dedicated profile. Playwright in the container uses `connectOverCDP("http://host.docker.internal:9222")`.
- **High risk:** this gives full control of that browser profile. Use a separate profile and start it on demand, never at login.

### `crate-doctor`

One command that checks every seam and prints pass, warn or fail for each:

- bridge reachable and token valid,
- host-network port forwarding (start a listener, ask the bridge to probe it; may need a `/v1/probe` verb),
- clipboard shim on the PATH,
- `TERM` and terminfo,
- clock skew,
- `/Users` alias,
- `GITLAB_HOST`, corp CA installed.

## Security summary

| Exposure | Mitigation |
|---|---|
| Container (agent) can open URLs on the Mac | `http(s)` only, rate-limited, logged |
| Container can read clipboard **images** | Images only, never text; logged. Accepted: screenshots may hold sensitive content. |
| Container can write the Mac clipboard | Optional verb; size cap |
| Other Mac processes or web pages calling the bridge | Loopback bind, bearer token, rejects requests with an `Origin` header |
| Host networking widens what the container can listen on | Lima binds forwards to Mac loopback only, the same exposure as today's `ports:` |

## Rollout order

1. **A** (host networking) + prompt fix. Revert the interim fixed-port diff in `compose.yaml`/`README.md` once A works.
2. **D** (path alias), a one-line win.
3. **B + C** (bridge, open + clipboard image) and `scripts/deploy` support for the bridge plist.
4. **F, G, E** (terminal, notifications, copy-out check).
5. **I**, `crate-doctor`.
6. Optional: **H, J, K**, timezone, file-watch measurements.

## Open questions

- Does Lima forward ports for processes in a `network_mode: host` container on Geoff's Colima VM type (`vz` vs `qemu`)? Test first, because everything in A depends on it.
- Claude Code's exact Linux clipboard command, and whether it needs `TARGETS` support.
- Is `/usr/bin/python3` present on both Macs without the Command Line Tools? If not, use a Swift binary.
- Does opencode's copy path use OSC 52 when `wl-copy` is absent?
- Should the bridge also serve the home-machine setup, or only the work Mac? It should be the same code; the port and token are per machine.
