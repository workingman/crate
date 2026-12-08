# Publishing / pulling the crate image (Cloudflare managed registry)

**Audience: the Claude (or human) on Geoff's HOME machine.** Goal: build the generic crate image
at home, push it to a registry in Geoff's *personal* Cloudflare account, and let his work Mac pull
it instead of building behind WARP.

Status: designed from the docs, **not yet run end to end**. `scripts/crate-push` and
`scripts/crate-pull` are untested -- verify each step below and fix the scripts where reality differs.

## Why this works

- The image is now fully generic: no corp CA at build time, no work config. The work "flavor" is
  data in `~/docker-home` (the CA at `~/.corp-ca.pem`, hooks in `~/.crate/start.d/`), applied by
  `entrypoint.sh` at container start. So one image serves both machines.
- Cloudflare's managed registry (`registry.cloudflare.com/<ACCOUNT_ID>/<image>:<tag>`, backed by R2)
  takes pushes via `wrangler containers push`, and wrangler can mint **short-lived** (default 15 min)
  push/pull credentials: `wrangler containers registries credentials registry.cloudflare.com --pull --json`.
  No static registry token anywhere.

## Part 1 -- publish from the home Mac

Prereqs: Colima running, `node` available, repo pulled (`git pull`, branch `fix/mcp-auth-regression`
or wherever it was merged), `.env` created from `.env.example` (UID/GID). Home Mac is not behind
WARP, so no CA setup is needed.

1. Log wrangler in to the **personal** account: `npx wrangler login` (OAuth). Note the account ID
   (`npx wrangler whoami`).
2. Build. First build is a full one (the Dockerfile changed a lot):
   ```
   ./scripts/crate-rebuild            # or add WITH_GCLOUD=0 to .env to skip gcloud
   ```
3. Sanity check the image: `./scripts/crate-versions` (the kubectl/helm lines print blank -- known, harmless).
4. Push:
   ```
   ./scripts/crate-push               # pushes crate:latest -> registry.cloudflare.com/<ACCOUNT_ID>/crate:latest
   npx wrangler containers images list
   ```
   Consider also pushing a dated tag: `docker tag crate:latest crate:2026-12-08 && ./scripts/crate-push 2026-12-08`.
5. **If the push is rejected for size** (the image is multi-GB: Playwright libs, Rust, gcloud, unminimize),
   try `WITH_GCLOUD=0`. If it still fails, use the GHCR fallback below. The docs only describe
   image-size limits in terms of Containers instance disk, so this is unverified either way.

## Part 2 -- pull on the work Mac (cross-account)

The registry belongs to the personal account, so pulling needs wrangler authenticated *as that
account*. The registry path embeds the personal account ID, and credentials come from the account you're
logged into -- there's no "share this registry with my work account" feature that I could find.
Options, simplest first:

a. **Wrangler auth profile (preferred).** `wrangler` has a global `--profile` flag for auth profiles.
   On the work Mac, log in to the personal account under a separate profile
   (check `npx wrangler login --help` for the exact syntax), then:
   ```
   CRATE_CF_ACCOUNT_ID=<personal account id> CRATE_CF_PROFILE=personal ./scripts/crate-pull
   docker compose up -d --force-recreate     # from ~/.local/opt/crate or the repo
   ```
   `crate-pull` fetches 15-minute pull-only creds, `docker login`s, pulls, and tags the result
   `crate:latest` so compose needs no changes. **Unverified:** the JSON field names of the
   credentials output; the script prints the keys it saw if it can't find username/password.
b. **Temporary logout/login** of the work account's wrangler on that Mac. Works, annoying.
c. **GHCR fallback** (no cross-account auth dance; `gh auth token` works as the password):
   ```
   # home Mac
   echo "$(gh auth token)" | docker login ghcr.io -u <github-user> --password-stdin
   docker tag crate:latest ghcr.io/<github-user>/crate:latest && docker push ghcr.io/<github-user>/crate:latest
   # work Mac
   docker pull ghcr.io/<github-user>/crate:latest && docker tag ghcr.io/<github-user>/crate:latest crate:latest
   ```
   Keep the package private. If this ends up the winner, replace `crate-push`/`crate-pull` internals.

WARP note (work Mac): the pull is done by the Docker daemon inside the Colima VM. If you see an
`x509: certificate signed by unknown authority` on pull, either turn WARP off for the pull or install
the CA into the VM. Later runs use the local copy.

## Part 3 -- first start on the work Mac

The work Mac's existing `~/docker-home` already holds `~/.corp-ca.pem` and the glab/ssh setup, so the
new entrypoint just works: it installs the CA at start. Its host-side `.env` needs
`GITLAB_HOST=gitlab.cfdata.org` (compose now defaults to gitlab.com). Verify after recreate:
`docker logs crate | head` shows "installed corporate CA", and `curl -sI https://github.com` works under WARP.

A *new* work machine would instead do: put the CA at `~/docker-home/.corp-ca.pem`, copy
`work/10-cloudflare-corp.sh` to `~/docker-home/.crate/start.d/`, set `GITLAB_HOST` in `.env`.

## TODO (deliberately deferred)

- **docker-home bootstrap + protection.** `~/docker-home` is hand-assembled, unversioned state
  (CA, skills, opencode/claude config, ssh keys, `~/.cargo`). Need either a bootstrap script/doc to
  create it on a fresh machine, and/or a backup story. For now: back it up by hand before touching it.
- Verify/rewrite `crate-push`/`crate-pull` once run for real; delete the UNTESTED banners.
- Optional: CI (GitHub Actions on an arm64 runner) to rebuild + push the volatile npm layer weekly.
