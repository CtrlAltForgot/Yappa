# Backend updates from the client

Added 2026-12-09. Server owners can update a Compose deployment of the Yappa
backend (the layout of the project's Unraid host) from **Server Admin >
Server Updates** in the client, by hand with one click or automatically.

## Parts

| Part | Where | Runs as |
| --- | --- | --- |
| Request/status API | `server/src/backend-update.js` | backend container (unprivileged, read-only root, no Docker access) |
| Host helper | `server/backend-updater.sh`, installed to `<deploy>/backend-updater/` | root, from cron every minute |
| Updater | `server/update-in-place.sh` (copy in `<deploy>/backend-updater/`) | root, started by the helper |
| Admin page | `client/lib/features/admin/backend_update_admin_section.dart` | owner's client |

## Flow

1. The owner presses **Update to X** (or automatic updates decide to). The
   backend writes `data/backend-update-request.json` containing only a random
   request id, `manual` or `auto`, and a timestamp.
2. Within a minute the helper's cron run sees the file, deletes it, and keeps
   only the id and mode. Any other content is ignored.
3. The helper asks GitHub itself for the releases of `CtrlAltForgot/Yappa`
   and picks the newest by version-sorting the tags (GitHub's list is not in
   release order: it puts `.9` before `.10`), reads that release
   (`releases/tags/<tag>`), requires the release body's
   `Exact source commit`, confirms through `git/ref/tags/<tag>`
   that the tag points at that commit, and downloads the source tarball of that
   exact commit over HTTPS. If that commit is already installed it reports
   `up_to_date`.
4. It runs the installed `update-in-place.sh` against the download: build the
   new image while the old backend runs, stop the backend, copy the previous
   code and `data/` to `<deploy>-update-backups/<timestamp>`, start the new
   backend (which applies database migrations on start), and put the previous
   code and data back if it is not healthy.
5. Progress lines and the result are written to
   `data/backend-update-status.json`; the backend serves them to the owner's
   client, which polls every three seconds and treats connection failures as
   "restarting" while it waits.
6. On success the helper records the installed tag and commit in
   `<deploy>/backend-updater/installed-release` and refreshes its own two
   scripts from the same verified commit.

The helper writes a heartbeat to the status file every minute, which is how
the backend knows it is installed. Without a heartbeat in the last five
minutes the button is disabled and the client shows the setup command.

Each run (helper version 4, 2026-12-15) also writes the host's IANA time zone
to `data/host-timezone` through the same rename, for the server calendar's
"server's local time" default. A server updated by an older helper gets the
file from the refreshed helper's next run, within a minute.

Each run (helper version 5, 2026-12-15) then calls
`src/voice-worker/setup.sh --auto`, which sets up or rebuilds the GPU voice
cloning worker for custom TTS voices when the machine can run it and
something changed, and otherwise returns at once (details in
[TTS.md](../internal/TTS.md#the-cloning-engine)). It never fails the run;
its output goes to `backend-updater/voice-worker.log`.

## Safeguards added after the first Unraid run (2026-12-09)

The first real run on Unraid rolled back and then left the server unreachable:

- The owner had installed the newest `main` by hand with `update-in-place.sh`
  (database version 13), but the helper's record still said release `.9`, so
  it "updated" to release `.11` (database version 12). That backend refused
  the newer database and the update rolled back, as designed.
- After the swap, the proxy kept failing with
  `lookup newchat-node on 127.0.0.11:53: no such host` until
  `docker restart yappa-proxy`.

Fixes: the backend writes its database version to `data/backend-info.json` at
start, and `update-in-place.sh` refuses (before changing anything) any code
whose `install-manifest.json` `databaseSchemaVersion` is lower. A manual run
of `update-in-place.sh` deletes the helper's `installed-release` record, since
the installed release is no longer known. `update-in-place.sh` restarts
`yappa-proxy` after every backend swap, including rollbacks.

## Automatic updates

The owner's switch is stored in `data/backend-update-settings.json`. When it is
on, the backend checks GitHub two minutes after start and then hourly, and
requests an update when the newest release's commit differs from the installed
one. A release whose update failed or was rolled back on this server is not
requested again automatically; the owner can still start it by hand.

## One-time setup

The helper itself has to be installed once on the host, and this backend
version (with the new API) has to be deployed once by hand, because older
backends do not have it:

```bash
# On the server as root (Unraid: web terminal)
curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/update-in-place.sh | bash
curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/backend-updater.sh | bash -s -- install
```

`install` copies both scripts into `<deploy>/backend-updater/` (root-owned)
and schedules `backend-updater.sh run` every minute: on Unraid through
`/boot/config/plugins/dynamix/yappa-backend-updater.cron` and `update_cron`
(survives reboots), elsewhere through `/etc/cron.d/yappa-backend-updater`.
`backend-updater.sh status` prints the last status and `uninstall` removes the
schedule. Set `YAPPA_DEPLOY_DIR` if the deployment is not
`/mnt/user/appdata/yappa`.

## Security notes

- The container gains no new privilege. Its only lever is "update to the
  newest published release, now"; it cannot name a version, URL, or command,
  and cannot cause a downgrade except to whatever GitHub lists as newest.
- The helper never writes through anything the container controls: the status
  file is created in the root-owned helper folder and renamed over the path in
  `data/` (rename replaces a planted symlink instead of following it). The
  helper refuses to run if the helper folder and `data/` are on different file
  systems, and uses `mv --no-copy` where coreutils supports it.
- Only `ownerOnly` routes can read the status, request an update, or change the
  setting; requests and setting changes use the account-mutation rate limit.
- The trust anchor is the same as the client updater's: GitHub over TLS and
  control of the repository and its release workflow. Releases are not signed;
  a compromised maintainer account or release would be installed. Signed
  release metadata is still required before this is called a secure update
  channel.
- The `Dockerfile` is replaced with the release's copy (backed up and put
  back on failure) since 2026-12-09, because the DJ app's tools live in the
  image. Updaters installed before then skip it until their helper scripts
  refresh after one successful update.
- Since 2026-12-15 `livekit.yaml` is rebuilt from `.env` with the
  release's `server/livekit-config.sh` (the same generator `start-yappa.sh`
  uses). `.env` is read as data, never sourced, and every value is checked
  before it reaches the YAML. If the result differs, the old file is kept as
  `livekit.yaml.previous`, the new one is written in place (owner and mode
  kept), `yappa-livekit` is restarted, and the old file is put back unless
  LiveKit is still running with no further restarts after
  `YAPPA_UPDATE_LIVEKIT_SETTLE_SECONDS` (default 15). A LiveKit problem never
  fails the backend update. Because the helper runs its installed copy of
  `update-in-place.sh`, this takes effect from the second update after a
  helper older than 2026-12-15.
- Changes to `docker-compose.yml`, `Caddyfile` or `.env` are never applied
  by this path; they still need the manual procedure in
  `docs/internal/PROJECT_PLAN.md`.

## Verification

`server/test/backend_update_integration.js` covers release parsing, the
backend's request/status rules (stale heartbeat, pending and stale requests,
in-progress refusal, auto-update and no-retry), owner-only routes, and the host
helper against a stand-in deployment with stand-in `curl` and `docker`: a
planted status symlink is not written through, a request that names another
version is ignored, a release installs and refreshes the helper, an unchanged
release reports up to date, a tag pointing at the wrong commit is refused, and
an unhealthy release is rolled back, with an older release listed first so the
newest has to be picked by version. On 2026-12-09 the helper's release lookup
was also run against live GitHub and chose `v0.1.0-dev.20261209.10` and its
commit correctly. It has not yet run on the Unraid host.
