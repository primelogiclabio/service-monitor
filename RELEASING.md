# Making a release

A release is a tag. The **Release** workflow (`.github/workflows/release.yml`) builds every file from it and leaves them in a **draft** GitHub release; nothing is public until you publish that draft. Publishing it starts the **Publish hub jar** workflow (`.github/workflows/publish-maven.yml`), which copies the hub jar to the project's Maven repository (see below).

What it builds, for version `X.Y.Z`:

| File | From |
|---|---|
| `svcmon-hub-X.Y.Z.jar` | the hub, built with the dashboard inside (`hub/src/main/resources/ui`), tested, and started once by `.github/release/smoke-hub-jar.sh` |
| `svcmon-hub-X.Y.Z-windows-x64.zip` | `hub/service/windows/build-package.ps1` (jar, WinSW, installer) |
| `svcmon-hub-X.Y.Z-linux.tar.gz` | the jar and `hub/service/linux/` |
| `svcmon-agent-X.Y.Z-<os>-<cpu>.tar.gz` | the agent and CLI for linux amd64/arm64, darwin amd64/arm64, freebsd amd64: a folder holding `svcmon` (mode 755), `LICENSE` and `NOTICE` |
| `svcmon-agent-X.Y.Z-windows-<cpu>.exe` | the agent and CLI for windows amd64/arm64, the program itself |
| `service-monitor-ui-X.Y.Z-dist.zip` | the dashboard alone |
| `SHA256SUMS` | a checksum of each file above |

The version comes only from the tag: the workflow sets the hub's version with Maven and the agent's with `-ldflags -X`, so `GET /api/v1/hub` and `svcmon version` report `X.Y.Z`. `pom.xml` stays `0.1.0-SNAPSHOT` in the repository.

## Steps

1. `main` is green in both repositories and the docs match the code (README, reference, design document, trust policy).
2. **Rehearse** (optional but cheap): Actions, **Release**, **Run workflow**, version `X.Y.Z-test`, dashboard ref `main`. It builds everything the same way, publishes nothing and keeps the files as a workflow artifact for 7 days.
3. **Tag the dashboard repository first**, since its build goes inside the hub jar:

   ```bash
   cd service-monitor-ui
   git switch main && git pull
   git tag vX.Y.Z && git push origin vX.Y.Z
   ```

4. **Tag this repository**: the same, in `service-monitor`. The workflow starts (it stops at once, naming the problem, if the dashboard tag is missing).
5. Open the draft under **Releases**. Download a file or two, check them against `SHA256SUMS`, run the hub jar and an agent from them.
6. Publish the draft. A version with a `-` (for example `0.2.0-rc.1`) is published as a pre-release.
7. Check the Maven copy: the **Publish hub jar** run for the release is green, and its summary gives the jar's address in the Maven repository. A pre-release is not copied.

## Mistakes

- A tag whose release is wrong: delete the draft release and the tag (`git push origin :refs/tags/vX.Y.Z`), fix, tag again. Do not move a tag that was published.
- Once a version is in the Maven repository it can never be replaced (the repository answers 409), so a mistake found after publishing is fixed in a new version. The workflow refuses a jar that differs from the one already there, and leaves an identical one alone, so running it again is safe.
- **Publish hub jar** failed: the GitHub release is published and unaffected. Fix the cause (often the token, below) and run the workflow by hand with the release's tag.
- There is no code-signing certificate (Windows and macOS warn about an unknown publisher). Each file of a real release instead has a build provenance attestation, made by the workflow on a tag run only, never on a rehearsal; check one with `gh attestation verify <file> --repo primelogiclabio/service-monitor`. If code signing is added, the trust policy (section 6) changes with it.

## The Maven repository

When a release is published, **Publish hub jar** copies `svcmon-hub-X.Y.Z.jar` to `https://repo.primelogiclab.io/releases` as `io.primelogiclab.tools:svcmon-hub:X.Y.Z`. It downloads the jar from the release rather than building it again, checks it against the release's `SHA256SUMS` and its build provenance attestation, uploads it with a generated pom that has no dependencies (the jar is a self-contained application), and downloads it back to compare. So `SHA256SUMS` and `gh attestation verify` hold for the Maven copy too. Only the hub jar goes there: the packages, the agents and the dashboard zip stay on the release page.

It runs on publishing, not on the tag, for two reasons: a draft is not public, and the repository never lets a version be replaced, which would pin a draft that is then fixed and tagged again.

It signs in with a token that may write only under `/releases/io/primelogiclab/tools/svcmon-hub/`, kept in this repository's secrets `REPO_TOKEN_NAME` (the token's name) and `REPO_TOKEN_SECRET`. Without them the workflow fails at once and says so. To copy a release that was published earlier (or before this workflow existed), start it by hand from the Actions tab with the release's tag, such as `v0.3.0`.
