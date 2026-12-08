# Publishing / pulling the crate image (Docker Hub, private repo)

**Audience: the Claude (or human) on Geoff's HOME machine.** Goal: build the generic crate image
at home, push it to a **private Docker Hub repo**, and let the work Mac pull it instead of building
behind WARP.

Status: designed, **not yet run end to end**. `scripts/crate-push` and `scripts/crate-pull` are
untested -- verify each step and fix the scripts where reality differs (then delete the UNTESTED banners).

## Why this works

- The image is fully generic: no corp CA at build time, no work config. The work "flavor" is data in
  `~/docker-home` (CA at `~/.corp-ca.pem`, hooks in `~/.crate/start.d/`), applied by `entrypoint.sh` at
  container start. One image serves both machines.
- **Keep the repo private.** The image bundles `claude-code` (proprietary) -- do not publish it publicly.
  Docker Hub's free tier includes 1 private repo, which is all this needs.

## Part 1 -- one-time Docker Hub setup

1. On hub.docker.com create a **private** repository named `crate` (`<dockerhub-user>/crate`).
2. Put `CRATE_REGISTRY_IMAGE=<dockerhub-user>/crate` in `.env` on every machine that pushes or pulls.
3. Tokens (avoid your account password; scope tightly):
   - Home Mac (pushes): `docker login -u <dockerhub-user>` with an access token that has **Read & Write**.
   - Work Mac (pulls only): a separate access token with **Read-only**. Revoke it if that Mac is ever in doubt.
   - Make sure Docker's credential store is the macOS Keychain (`"credsStore": "osxkeychain"` in
     `~/.docker/config.json`) so tokens aren't stored in plaintext.

## Part 2 -- publish from the home Mac

Prereqs: Colima running, repo pulled (`git pull`), `.env` created from `.env.example` (UID/GID +
`CRATE_REGISTRY_IMAGE`). The home Mac isn't behind WARP, so no CA setup is needed.

```
./scripts/crate-rebuild            # first build is a full one; add WITH_GCLOUD=0 to .env to skip gcloud
./scripts/crate-versions           # sanity check (kubectl/helm lines print blank -- known, harmless)
./scripts/crate-push               # pushes :latest
./scripts/crate-push 2026-12-08    # ...and also a dated tag, worth doing for rollback
```

## Part 3 -- pull on the work Mac

```
docker login -u <dockerhub-user>   # read-only token
./scripts/crate-pull               # pulls $CRATE_REGISTRY_IMAGE:latest, tags it crate:latest
./scripts/deploy                   # refresh ~/.local/opt/crate (compose.yaml + .env)
docker compose -f ~/.local/opt/crate/compose.yaml up -d --force-recreate
```

- The pull is done by the Docker daemon inside the Colima VM. If you get `x509: certificate signed by
  unknown authority`, turn WARP off for that one pull (later runs use the local copy).
- The work Mac's existing `~/docker-home` already holds `~/.corp-ca.pem` and the glab/ssh setup, so the new
  entrypoint just works. Its `.env` needs `GITLAB_HOST=gitlab.cfdata.org` (compose now defaults to gitlab.com).
- Verify: `docker logs crate | head` shows "installed corporate CA", and `curl -sI https://github.com` works under WARP.
- A *new* work machine: put the CA at `~/docker-home/.corp-ca.pem`, copy `work/10-cloudflare-corp.sh` to
  `~/docker-home/.crate/start.d/`, set `GITLAB_HOST` in `.env`.

## TODO (deliberately deferred)

- **Move to the Cloudflare managed registry later** (dogfooding + short-lived creds instead of a static
  Docker Hub token). Researched from docs, nothing tested:
  - Registry path: `registry.cloudflare.com/<ACCOUNT_ID>/crate:<tag>`, backed by R2.
  - Push: `wrangler containers push crate:latest` (needs `wrangler login` as the owning account).
  - Pull creds: `wrangler containers registries credentials registry.cloudflare.com --pull --json`
    (15-min default, `--expiration-minutes`), feed to `docker login --password-stdin`. JSON field names unverified.
  - Open questions: does it accept a multi-GB image? Registry is per-account, so the work Mac needs a wrangler
    auth profile (`--profile`) for the *personal* account -- check `wrangler login --help` for syntax.
  - To switch: change `crate-push`/`crate-pull` internals, keep `CRATE_REGISTRY_IMAGE` semantics.
- **docker-home bootstrap + protection.** `~/docker-home` is hand-assembled, unversioned state (CA, skills,
  opencode/claude config, ssh keys, `~/.cargo`). Need a bootstrap script/doc for a fresh machine and/or a backup
  story. For now: back it up by hand before touching it.
- Optional: CI (GitHub Actions on an arm64 runner) to rebuild + push the volatile npm layer weekly.
