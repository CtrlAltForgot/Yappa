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

1. Run the manual `Build Yappa Linux` and `Build Yappa Windows` workflows on
   the exact commit and wait for both to succeed.
2. Either push a pretest tag for that same commit (for example
   `v0.1.0-dev.20261208`), or run `Publish Pretest Release` manually with a
   new tag name and that commit; the manual run creates the tag.
   Each build workflow runs two jobs in parallel, `validate` (the shared
   client gate and install contract) and `build` (package, evidence,
   attestation). The run only counts as successful when both pass. Runs are
   grouped by commit, so builds of different commits never wait for each
   other; the Flutter SDK and the validation Cargo build are cached.
3. The `Publish Pretest Release` workflow downloads those two runs' artifacts,
   verifies their recorded SHA-256 checksums, and creates a GitHub prerelease
   with the packages and their evidence files. It never rebuilds and never
   marks the release as stable or latest. It fails if either build is missing.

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
