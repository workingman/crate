# work/

Cloudflare-corp-specific bits, kept out of the generic image on purpose. Nothing here is
baked in or required to build. If this ever needs to be private, move the directory to its
own repo -- nothing else in crate references it.

- `10-cloudflare-corp.sh` -- startup hook. Copy to `~/.crate/start.d/` in the persistent home.
