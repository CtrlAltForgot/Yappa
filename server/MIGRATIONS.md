# Yappa Database Migration and Rollback Contract

Yappa's SQLite schema is forward-only. The current supported schema version is
recorded in `schema_migrations`; the backend refuses to open a database whose
version is newer than the running code supports.

## Startup behavior

Schema creation, additive migrations, default configuration, and version
journaling run in one SQLite transaction. A failed statement rolls back all
schema and data changes from that startup attempt. The version row is written
only after every migration succeeds.

This protects against partial migration. It does not make an old Yappa binary
compatible with a new database and does not replace a backup.

## Before upgrading

Create and inspect an encrypted backup while the currently installed version
is still running:

```bash
./backup-yappa.sh /secure/path/yappa-before-upgrade-YYYY-MM-DD.tar.gz.age
age --decrypt /secure/path/yappa-before-upgrade-YYYY-MM-DD.tar.gz.age | tar -tzf -
```

Keep the matching Yappa source/image revision with the backup. Do not copy a
live SQLite file independently of its WAL; use the supplied backup command,
which pauses the application backend and includes the complete `data/` tree.

The Linux lifecycle performs this sequence with:

```bash
./install-yappa.sh upgrade \
  --local-bundle /path/yappa-server-VERSION.tar.gz \
  --sha256 FULL_LOWERCASE_SHA256 \
  --backup /secure/path/yappa-before-upgrade-YYYY-MM-DD.tar.gz.age
```

It first verifies the running installation, creates and independently verifies
the encrypted backup, stops the stack, installs the checksum-pinned candidate
beside the active directory, copies the stopped state, checks its path, schema,
and SQLite integrity, then swaps directory names. The candidate must start and
pass operational verification. Otherwise, Yappa restores and verifies the
previous installation and retains the failed candidate for investigation.

## Rollback

Never point an older binary at a database that a newer version migrated. A
software rollback is a complete data restore:

1. Stop the Yappa stack.
2. Preserve the failed/newer installation for investigation.
3. Restore the pre-upgrade `.env` and `data/` together into an empty,
   access-controlled Yappa directory.
4. Apply mode `0600` to the restored `.env`.
5. Start the exact Yappa revision that created the backup.
6. Verify health, server identity, users, channels, messages, attachments,
   voice configuration, and the recorded schema version before reopening
   public access.

Do not merge selected tables from different schema versions. An encrypted
channel also cannot be rolled back in place to plaintext; restoring an older
whole-server backup intentionally loses all activity after that backup.

After a lifecycle upgrade, the pre-upgrade installation is retained as the
adjacent `.rollback` directory. An explicit rollback first backs up and
verifies the newer state, then swaps back and requires the older installation
to start and pass operational verification:

```bash
./install-yappa.sh rollback \
  --backup /secure/path/yappa-before-rollback-YYYY-MM-DD.tar.gz.age
```

The newer installation is retained as `.pre-rollback`, so post-upgrade
activity is not silently deleted. Rollback intentionally makes the older
snapshot active; reconcile or restore newer activity only through a separately
reviewed recovery procedure, never by merging databases.

## Requirements for future migrations

Every schema change must:

- increment `CURRENT_SCHEMA_VERSION`;
- run inside the existing initialization transaction;
- record its version only after success;
- preserve existing data unless a separately documented destructive migration
  has explicit operator confirmation and recovery instructions;
- include a fixture beginning at the previous schema version;
- test successful data preservation, failure rollback, and rejection by an
  older supported-version boundary;
- update `../docs/internal/PROJECT_PLAN.md`, `../docs/security/SECURITY_PLAN.md`, this document, and deployment
  release notes;
- be deployed only after an encrypted pre-upgrade backup is created and
  restorable.

Schema version `1` is the journaled baseline. Its migration tests cover a
legacy plaintext database, preservation and honest `legacy` labeling, the
one-way E2EE guard, future-version refusal without mutation, and complete DDL
rollback after an injected uniqueness failure.

Schema version `2` adds `client_operation_id` to opaque MLS delivery rows and a
partial unique index over `(uploader_device_id, client_operation_id)`. Existing
version-1 rows retain their wire bytes and receive `NULL`; all new API writes
require a bounded operation id. A version-1 fixture verifies the additive
migration and row preservation. Rollback to a version-1 binary requires the
normal complete pre-upgrade restore.

Schema version `3` adds `mls_device_credentials`, a bounded durable directory
of MLS leaf signature keys and their YUID authorization signatures. New
KeyPackage registration records the verified credential in the same
transaction as its private-material advertisement. Migration backfills
distinct bindings from existing KeyPackage history without changing or
restoring consumed KeyPackage wire bytes. Active authenticated clients may
read the directory; revoked devices and banned accounts are excluded. A
version-2 fixture proves the binding fields are preserved by the additive
backfill. Rollback to schema 2 requires the normal complete pre-upgrade
restore.

Schema version `4` establishes indefinite chat-attachment retention as the
default public-release policy. It changes fresh-server retention to `0`, resets
existing server settings to `0`, and clears `expires_at` from every active
ordinary and encrypted attachment so previously scheduled cleanup cannot
silently remove chat history after upgrade. Explicitly deleted rows remain
deleted and are not resurrected. A version-3 fixture proves the setting and
active attachment are preserved while their implicit expiry is removed.
Rollback to schema 3 requires the normal complete pre-upgrade restore; opening
the migrated database with a schema-3 binary is forbidden.

The 2026-09-29 owner Storage control uses the existing retention column and
does not require another schema migration. A nonzero 1-3650 day setting applies
only to new ordinary and encrypted uploads. Setting retention back to `0`
clears pending expiry from still-active attachments in the same transaction as
the policy update; it never revives deleted rows. A tested message-deletion
path first tombstones and detaches every linked attachment, including expired
ones, so its parent message can be removed without a foreign-key failure.

Schema 5 adds `history_recovery_device_keys`, a dedicated, YUID-authorized
X25519 public-key directory for explicit same-account encrypted-history
recovery. It contains no recovery private keys, transferred history, or
plaintext.

Schema 6 adds `history_recovery_transfers` and
`history_recovery_transfer_chunks` for bounded opaque same-account
device-assisted recovery delivery. The backend stores routing/range metadata,
the signed manifest, hashes, and ciphertext chunks only. Source and destination
authorization, exact-retry conflict detection, finalization, expiry,
cancellation, and consumption are enforced by the API.

Schema 7 adds `calendar_settings` (one row: enabled flag, IANA time zone, and
the role lists allowed to view and edit) and `calendar_events` for the optional
server calendar. Both are new tables; no existing table or row changes. Event
titles, descriptions, locations, and times are stored as plaintext. The
calendar integration test rebuilds a schema-6 database, reopens it, and
confirms schema 7, preserved users and channels, an empty event table, and a
calendar that starts switched off.

Schema 8 adds the nullable `users.kicked_at` column. A kick sets it and the
member's next successful sign-in clears it; while set, the account is left out
of the member list. No existing row changes. The moderation integration test
rebuilds a schema-7 database, reopens it, and confirms schema 8 with accounts
preserved and nobody marked as kicked.

Schema 9 adds channel categories and the placement of server apps in the
channel list: new `channel_categories` and `server_app_placements` tables and
a nullable `channels.category_id` column (with an index on
`category_id, position`). During the upgrade, a database with no categories
gets "Text Feeds" and "Voice Decks", every voice channel goes into the second
and every other channel into the first, matching the grouping older clients
showed. Each known app (only `calendar` today) gets a placement row above the
first category. Channel names, messages and positions are unchanged. The
channel layout integration test builds a fresh database and a rebuilt
schema-8 database and confirms both, and that reopening does not recreate
categories the owner deleted. Because schema 10 was developed in parallel,
the category column and seeding are applied whenever `channels.category_id`
is missing, not only below version 9, so a database that reached version 10
first still gets categories. Neither schema 9 nor 10 had been deployed to Unraid as of 2026-12-09.

Schema 10 moves every voice channel that holds no legacy messages from
`legacy`/`0` to `e2ee`/`1`, so each voice channel carries its own MLS side text
feed. Voice channels never accepted messages, so no plaintext history is
reclassified; the update trigger still forbids any later downgrade. Newly
seeded and newly created voice channels start at `e2ee`/`1`. No table or
column changes. The E2EE schema integration test migrates a legacy voice row
and confirms it arrives at `e2ee`/`1` while the legacy text row and its
message stay `legacy`/`0`. Schema 9 (channel categories) was developed in
parallel and landed after schema 10; its migration runs by structure, so
databases upgraded straight to 10 still get categories.

Schema 11 adds `calendar_events.color` (`TEXT NOT NULL DEFAULT ''`) and the
`calendar_attachments` table (event files; a row with no event is a pending
upload). Existing events keep their content and get the default colour. Both
are applied by structure (`CREATE TABLE IF NOT EXISTS` and a column check), so
a database that reached a later number on a parallel branch still gets them.
The calendar integration test rebuilds a schema-10 database and confirms the
migration. Not deployed to Unraid as of 2026-12-09.
Schema 12 adds the shared server files tables: `file_library_settings` (one
row: enabled flag, view and upload roles, total and per-file limits, off by
default), `file_library_folders` and `file_library_files` (display name,
random stored name, size, MIME type, SHA-256, uploader). All are created with
`CREATE TABLE IF NOT EXISTS`, so the step does not depend on the version
number and applies cleanly whichever parallel schema lands first. No existing
table or row changes. The Files app placement is added by
`ensureAppPlacements`. Not deployed to Unraid as of 2026-12-09.
Schema 13 adds `users.name_font` and `users.message_font` (nullable `TEXT`):
the bundled client font a member chose for their name and their messages on
this server. Values are limited to the ids in `server/src/profile-fonts.js`;
an unknown stored id reads back as no choice. Both columns are added by a
column check outside the version gate, so the step applies whichever parallel
schema lands first. No existing row changes. Not deployed to Unraid as of
2026-12-09.
Schema 14 adds `server_settings.display_name_min_length` (`INTEGER NOT NULL
DEFAULT 2`): the shortest display name the server accepts, 1 to 32. It is
added by a column check outside the version gate, and the existing settings
row reads the old fixed minimum of 2, so no behaviour changes until the owner
lowers or raises it. Existing display names are never rewritten.

Schema 15 adds the DJ app tables: `dj_settings` (one row: enabled flag, view
and queue roles, longest song, songs per person, voteskip percent, autoplay
playlist; off by default), `dj_queue`, `dj_playlists`, `dj_playlist_tracks`
and `dj_history`. All are created with `CREATE TABLE IF NOT EXISTS`, so the
step applies whichever parallel schema lands first. No existing table or row
changes. The DJ app placement is added by `ensureAppPlacements`. Song files
live outside the database in `<server>/dj/cache` and can be deleted at any
time. Not deployed to Unraid as of 2026-12-09.

Schema 16 adds `channels.voice_settings` (TEXT, JSON; NULL means every
setting at its default) for per-voice-deck quality settings. The column is
added by a column check outside the version gate, so it arrives whichever
parallel schema lands first. No existing row changes: every deck reads the
defaults (96 kbps microphone, DTX off, 720p camera, no screen share ceiling,
no member limit) until the owner edits it. Not deployed to Unraid as of
2026-12-09.

Schema 17 adds `channels.enhanced_encryption` (`0`/`1`, default `0`, with a
`CHECK`): the per-channel switch for a fresh voice key on every join and no
history transfer to other devices. It is added by a column check outside the
version gate. Every existing channel reads `0`, so nothing changes until the
owner switches it on for a channel. Not deployed to Unraid as of 2026-12-09.

Schema 21 adds `calendar_settings.timezone_mode` (`TEXT NOT NULL DEFAULT
'host'`): whether the server calendar follows the host machine's time zone
(`host`) or the zone stored in `timezone` (`custom`). It is added by a column
check outside the version gate. A row still holding the old default `UTC` is
set to `host`; any other stored zone was picked by the owner and is set to
`custom`, so its calendar does not change. Timed events are stored as UTC
instants, so following the host only changes how their wall-clock times are
shown. Not deployed to Unraid as of 2026-12-15.

Schema 22 adds `users.presence_status` (nullable; NULL means online) and the
`notification_preferences` table (per member mute or persistent setting for
the server or one channel, with an optional end time). Both are added by
structure checks outside the version gate. Rolling back to schema 21 code
needs the pre-upgrade backup like any other step. Not deployed to Unraid as
of 2026-12-15.

The distributable install manifest must equal the backend's current schema.
Upgrade, fresh-restore, and install verification fail closed for the next
unknown schema until a matching backend migration is shipped.

The production Unraid database migrated from version 1 to version 2 on
2026-07-24 after its encrypted pre-upgrade archive checksum was verified.
Post-migration inspection confirmed schema 2, the operation column and index,
and preservation of one user and ten legacy messages.

The same production database migrated from version 2 to version 3 on
2026-07-24 after checksum verification of
`yappa-pre-schema3-20260724.tar.gz.enc`. Post-migration inspection confirmed
schema 3, the credential table, zero expected pre-activation credential rows,
and preservation of one user, ten legacy messages, and zero MLS deliveries.
The backend health check passed and the container remained UID/GID 1000 with
`no-new-privileges`.

Schema version 4 had not been deployed as of the 2026-07-28 record. On
2026-09-29, the live server was confirmed at schema 3 and lacked
`/api/server/storage`. An encrypted pre-upgrade backup was created and
independently restore-tested (schema 3, two users, 18 messages). A separate
restored copy migrated to schema 6 with two users, 18 messages, four attachment
records, no active attachment expiries, no foreign-key violations, and SQLite
integrity `ok`. The live server then migrated to schema 6 with those same
counts and integrity results, and passed installation verification for HTTPS,
realtime, and guarded LiveKit routes. The encrypted backup and previous runtime
are retained for recovery. An unauthenticated Storage request now returns 401
instead of 404. The owner confirmed Storage figures load in the rebuilt Linux
client. The message-deletion repair passed synthetic authenticated tests, but
no production message was deleted during acceptance.

On 2026-07-24, the production schema-3 installation completed a real
passphrase-encrypted backup with checksum-verified `age` v1.3.1 and the bundled
isolated restore verifier. SQLite integrity, schema version 3, one user, ten
legacy messages, the required `.env`, and the persistent server identity all
passed. The verifier removed its restored copy, no partial backup remained,
and the production backend automatically resumed healthy.

[Project home](../README.md) · [Documentation index](../docs/README.md) · [Server overview](README.md)
