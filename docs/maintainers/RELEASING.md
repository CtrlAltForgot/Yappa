# Releasing Yappa

## Version and tag format

- Development artifacts use the centralized version in
  `.github/release-versions.json` (`0.1.0-dev` currently).
- Pretest tags use `v0.1.0-dev.YYYYMMDD` with a numeric suffix for same-day
  replacements, for example `v0.1.0-dev.20260802.3`.
- Production-style `v*` tags trigger the exact-release contract, which rejects
  development, mismatched, or unpublished versions. Publication remains a
  separately authorized operation.

## Candidate checklist

1. Freeze the exact commit and update status, limitations, changelog, and notes.
2. Run backend locked install, production audit, full `npm test`, shared client
   validation, and applicable server/platform contract workflows.
3. Run each intended platform's manual packaging workflow on the exact commit.
4. Review native multi-client/platform evidence and every security claim.
5. Verify archive contents, startup smoke results, checksums, SPDX SBOM evidence,
   build provenance/attestations, and absence of secrets/build paths.
6. Confirm database/config schema compatibility, backup/restore requirements,
   signing/notarization status, and rollback instructions.
7. Publish release notes that state audience, support, signing, security review,
   platform validation, exact commit, checksums, known limitations, and replacement.

Current artifacts are unsigned. Do not imply that checksums, SPDX evidence, or
GitHub attestations replace platform signing or independent security review.

## Publishing a pretest

Everyday pretests are **Linux-only**. The Windows build is slow and is only
made for milestone releases, when the project owner asks for one.

Everyday (Linux-only) pretest:

1. Run the manual `Build Yappa Linux` workflow on the exact commit and wait
   for it to succeed. Do not run `Build Yappa Windows`.
2. Run `Publish Pretest Release` manually with a new tag name and that commit,
   leaving `windows` unticked; the run creates the tag.

Milestone (Linux + Windows) release:

1. Run both `Build Yappa Linux` and `Build Yappa Windows` on the exact commit
   and wait for both to succeed.
2. Run `Publish Pretest Release` manually with a new tag, that commit, and
   `windows` ticked. It fails if the Windows build is missing.

Pushing a pretest tag instead of running the workflow manually publishes the
Linux build, plus the Windows build if a successful one exists for that commit.

Each build workflow runs two jobs in parallel, `validate` (the shared client
gate and install contract) and `build` (package, evidence, attestation). The
run only counts as successful when both pass. Runs are grouped by commit, so
builds of different commits never wait for each other; the Flutter SDK and the
validation Cargo build are cached. The Windows packaging job also caches
the compiled Rust dependencies of the MLS bridge and noise suppressor
(`YAPPA_CARGO_TARGET_ROOT`, outside `client/build/`, which the build script
deletes); only runs on `main` save that cache, and Yappa's own crates are
always rebuilt.

The publisher downloads the build runs' artifacts, verifies their recorded
SHA-256 checksums, and creates a GitHub prerelease with the packages and their
evidence files. It never rebuilds and never marks the release as stable or
latest.

The in-app updater only offers a release that carries a package for the
running platform, so Windows clients ignore Linux-only pretests and stay on
the newest milestone release until the next one. The backend updater installs
from the release's source commit and is unaffected.

The production `Public Release Gate` also runs for every `v*` tag and is
expected to reject development tags; that rejection does not affect a pretest.

## Superseded and rollback handling

Keep historical tags/releases. Mark replaced builds as prereleases and prefix
their titles `[Superseded]`; link prominently to the replacement. Never make an
older test build stable or GitHub's “Latest” release. Roll back application
state only through the matching encrypted backup/configuration and software
revision described in [server/MIGRATIONS.md](../../server/MIGRATIONS.md).

[Project home](../../README.md) · [Documentation index](../README.md) ·
[Release engineering](RELEASE_ENGINEERING.md)
