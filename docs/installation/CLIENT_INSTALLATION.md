# Client Installation

Yappa publishes unsigned pre-alpha test builds through
[GitHub Releases](https://github.com/CtrlAltForgot/Yappa/releases). Current
public pretest artifacts target Linux x64 and Windows x64. Most pretests carry
only the Linux package; Windows packages ship with milestone releases, and
the in-app updater on Windows waits for those. Review the release
notes, checksum/evidence files, [project status](../PROJECT_STATUS.md), and
[known limitations](../KNOWN_LIMITATIONS.md) before using a build.

There is no installer yet. Extract the archive, keep its files together, and
run the executable for your platform. Operating systems may warn because
builds are not signed. Do not bypass organization security policy to run
Yappa.

## Updating

Packaged builds from the December 2026 pretest onward check the project's
GitHub Releases page when Yappa starts, every twenty minutes while it runs,
and when you return to its window. When a newer
release exists, a strip at the top of the window offers **Update now**. Yappa
downloads the package for your platform, verifies its SHA-256 against the
release, unpacks it next to the current folder, then closes, replaces the
whole application folder, and starts the new version. Saved servers, sign-ins,
and settings live outside that folder and are kept. If anything fails, the
existing version stays in place.

The check is a plain HTTPS request to GitHub and sends no Yappa account or
server information. Updates are as trustworthy as the GitHub release they come
from: packages are not code-signed, so this does not protect against a
compromised release. Yappa must be able to write to its own folder and the
folder that contains it; otherwise use the download page. Builds older than
the December 2026 pretest must be replaced by hand once.

For source builds, use the [client README](../../client/README.md). For
connection problems, see [troubleshooting](../troubleshooting/TROUBLESHOOTING.md).

[Project home](../../README.md) · [Documentation index](../README.md)
