## Service Monitor @VERSION@

The hub is one jar; the agent is one program. There is no code-signing certificate, so Windows and macOS may warn about an unknown publisher. Check a download against `SHA256SUMS`, and to see that this project's release workflow built it, run `gh attestation verify <file> --repo primelogiclabio/service-monitor`.

## Install

Hub first, then an agent on each server you want to watch. The hub needs Java 21 or newer; the agent needs nothing.

**1. The hub.** Download `svcmon-hub-@VERSION@-windows-x64.zip` (or `svcmon-hub-@VERSION@-linux.tar.gz`) and `SHA256SUMS`, and check the download (see *Check a download* below).

```powershell
# Windows: unzip, then in an elevated PowerShell inside the folder
.\install.ps1 -DryRun     # shows the plan and changes nothing
.\install.ps1             # -JavaPath, -Port, -InstallDir and -DataDir change the defaults
```

```bash
# Linux: unpack, then
sudo ./install.sh --dry-run
sudo ./install.sh         # --java, --port, --install-dir, --config-dir and --data-dir change the defaults
```

The installer registers a service that starts at boot, waits until the hub answers, and prints an **admin token once**, for the command line: keep it. Open <http://localhost:8080> (the port you chose) from the same network and sign in as `admin` with the password `admin`; the hub then asks you to choose a new password before anything else. That first password works only from the internal network. Settings are in `application.yml`; restart the service after changing it. Just trying it? `java -jar svcmon-hub-@VERSION@.jar` runs the hub without a service, and `... init` writes an `application.yml` with every setting commented out.

**2. An agent on each server.** In the dashboard open *Add server* to get an enrollment token. Download the agent for the server's platform and check it. On Linux, macOS and FreeBSD unpack it (`tar -xzf svcmon-agent-@VERSION@-<os>-<cpu>.tar.gz`): its folder holds the program `svcmon`, ready to run. On Windows rename the `.exe` to `svcmon.exe`. Put the program where it will stay (the service runs it from there), then as Administrator or root:

```bash
svcmon agent install --hub http://your-hub:8080 --token svm_e_...
```

**3. Say what to watch**, on that server, with no hub login (nothing is monitored on its own):

```bash
svcmon agent services --filter nginx
svcmon agent check add service nginx.service
svcmon agent check add disk / --warn 80 --crit 90
```

## Upgrade

An upgrade keeps the hub's database, settings and tokens, and each agent's `agent.json`, `checks.json` and `assigned.json`; nothing is enrolled again. Do the hub first, then the agents. Copy the hub's data folder first if you want a way back.

**The hub.** Unpack the new package and run the installer again. It reads its folders back from the installed service, so the folder options can be left out, and it keeps the port in `application.yml` unless you pass `-Port` (`--port`). On Windows run the dry run from an elevated PowerShell: the data folder is named in a file only it can read. The dry run says "upgrade" and lists what is kept; the real run stops the service, replaces the jar and starts it again, and the database is migrated at start. The dashboard is inside the jar, so it is upgraded too; if your `application.yml` still has a `ui-dir:` line the hub serves that older folder instead, so remove the line. Check with `svcmon hub` or `GET /api/v1/hub`.

**From 0.1 (people signed in with a token or the local admin account).** People now sign in as users. The local admin account becomes the user `admin` with the same password, and its old sign-ins end. Old settings stop the hub with a message naming what replaced them, also when they come from environment variables: `svcmon.local-admin.*`, `svcmon.jwt.*` (a sign-in provider's tokens are no longer accepted) and `svcmon.ui.proxy.*` (the dashboard always signs in with hub accounts). Remove them. A sign-in gateway in front of the hub becomes a gate only: see "Behind a sign-in gateway" in the reference. The hub now keeps an audit of sign-ins (30 days) and changes (365 days), which administrators read in Settings > Activity.

**From 0.4.0.** Nothing to do. The Windows hub installer now reads `-InstallDir` and `-DataDir` back from the installed service, as the Linux one does, and refuses a folder that differs. 0.4.0's moved a hub in folders of your choice back to the standard folders, with a new settings file and an empty database, when an upgrade left the two options out. After a plain uninstall of such a hub, `uninstall.ps1` prints the two options that a later install or `-Purge` needs.

**From 0.3.0.** Nothing to do. The agent for Linux, macOS and FreeBSD now comes as a tarball (`svcmon-agent-@VERSION@-<os>-<cpu>.tar.gz`) holding the program `svcmon`, ready to run, instead of a bare file to rename and make executable; Windows keeps the `.exe`. A script that downloads the agent needs the new name and an unpack step (see *An agent* below). The Linux hub installer takes `--install-dir`, `--config-dir` and `--data-dir` to put the hub in folders of your choice, and an upgrade reads them back from the installed service. `uninstall.sh` now removes only what the installer put there: an `/opt/svcmon-hub` or `/etc/svcmon-hub` that holds other files is kept and named, not deleted with them. The hub jar is no longer copied to the project's Maven repository (0.3.0's was); download it from this page.

**From 0.2.3.** Nothing to do, unless an HTTP check has a user name or password in its URL (`https://user:pw@host/`). HTTP checks do not sign in: they show that the system behind a URL answers, and such a URL is now refused, because a check's address is shown to anyone who can read checks and printed in alerts. The upgrade removes stored logins from check URLs and from names made from them (migration V9). A check the hub runs behaves as before (the hub never sent the login); one an agent runs now gets the page's own answer, so for a page behind a login add 401 to its accepted status codes (`200-299,401`). An agent's `checks.json` that still has such a URL gets that entry rejected while the check keeps running without the login: take the login out of the file. Agents before this version write a rejected entry's URL, login included, to their log, so upgrade them too or fix the file first. Each token now records who made it: the person, the API token (the command line's, say), the join key or enrollment token an agent registered with, or the hub at start-up. Settings > API tokens, Agents and the Add server page show it, and so do `svcmon token list` and `svcmon join-key list`. Tokens made before the upgrade show none; the database gains the columns at start (migration V8). In Activity, making or revoking a token or join key now names it, with the first 8 characters of its id. A token a person makes from now on (in the dashboard, or with a token they made) acts for them: it stops while they are disabled (403 `token_suspended`), can only read while they are read-only, and is revoked when their account is deleted. Agents' credentials, the hub's own tokens and tokens made before the upgrade act for nobody and keep working (migration V10). An agent no longer keeps HTTP header values (often a token for another system) in `assigned.json`, only in memory; the hub's first answer rewrites the file without them. Started while the hub is down, an agent runs its other checks from the file and the ones with headers once the hub answers. The hub now stores alert channel secrets and HTTP check header values encrypted: at its first start it makes `secrets-key.json` in the data folder and encrypts the ones already stored. Back that file up, apart from the database if you can (`svcmon.secrets.key-file` keeps it elsewhere); without it they cannot be read, and the hub refuses to start rather than lose them. An older hub cannot read them, so going back needs the copy of the data folder taken before the upgrade. `java -jar svcmon-hub.jar secrets status` shows how they stand. A server's alerts can now be held back while it is restarted: an admin opens a maintenance window (`svcmon maintenance start web01 30m`, or the server's page in the dashboard), or the server opens one for itself (`sudo svcmon agent maintenance 20m`, with an agent of this version, for at most `svcmon.maintenance.agent-max-minutes`, 60; `svcmon.maintenance.agent-allowed: false` leaves windows to admins). The database gains its table at start (migration V11); see "Maintenance" in the reference. Switching an alert channel on or off (`svcmon alert enable` or `disable`, or the dashboard's switch) now keeps its settings: 0.2.3 refused it for an email channel and dropped a webhook's headers. A failed alert delivery now names the receiver's host and port and why (refused, unknown host, no answer in time, TLS).

**From 0.2.2.** Nothing to do. HTTP checks' header values (often an API token) are now masked in every API answer (`********`), like the alert channels' secrets. The dashboard and anything that sends a check back as it read it keep working: a masked value keeps the stored one. A script that read header values from the API now sees the mask; the agent that runs the check still gets the real values.

**From 0.2.1.** Nothing to do. The sign-in page looks the same from everywhere: there is no refusal screen, and a sign-in refused for where the browser is says so like a wrong password, without saying whether the hub counts the browser as inside or outside its internal network. `GET /api/v1/session` answers `network` and `address` only to someone signed in, and no longer has `signInAllowed`, `signInRefusal` or the provider's `allowed`. Settings > Access still shows how the hub sees the browser to people signed in.

**From 0.2.0.** Nothing to do. Sign-in with Keycloak works now: Keycloak refused 0.2.0's proof (the sign-in ended with `provider_refused` and the hub logged `400 invalid_client`), because it had no issue time and lasted five minutes. The hub's proof now lasts a minute and carries its issue time, and the hub's log says why when a provider refuses it.

**From 0.1.0.** Nothing to do. The hub can now sign people in with an identity provider (OpenID Connect: Keycloak, Entra ID, Okta, Auth0 and others), with its own key pair instead of a client secret; it stays off until `svcmon.oidc.issuer` is set, and the database gains its columns at start (migration V7). With a provider, people outside the internal network sign in with it only. See "Sign-in with an identity provider" in the reference.

**A hub that people reach from outside the internal network** refuses them until `svcmon.access.allow-outside: true` is set in `application.yml`, and then lets them sign in over HTTPS only. The proxy in front of it must send `X-Forwarded-For` and `X-Forwarded-Proto`. The command line's API tokens work from inside only. Agents are not affected.

**An agent.** Do not run `agent install` again. Stop the service, replace the program file with the new `svcmon` (on Windows the new `.exe`, renamed to `svcmon.exe`), start it:

```powershell
# Windows, elevated PowerShell
Stop-Service svcmon-agent
Copy-Item .\svcmon-agent-@VERSION@-windows-amd64.exe C:\path\to\the\installed\svcmon.exe -Force
Start-Service svcmon-agent
```

```bash
# Linux, as root
tar -xzf svcmon-agent-@VERSION@-linux-amd64.tar.gz
systemctl stop svcmon-agent
cp svcmon-agent-@VERSION@-linux-amd64/svcmon /path/to/the/installed/svcmon
systemctl start svcmon-agent
```

A stop of a few seconds is far below the 90 seconds before the hub shows a server offline. Check with `svcmon version`. More in the [README](https://github.com/primelogiclabio/service-monitor#readme) and its [reference](https://github.com/primelogiclabio/service-monitor/blob/main/docs/service-monitor-reference.md#upgrading).

## Files

GitHub adds two "Source code" archives to every release; they are not needed to install.

| File | What it is |
|---|---|
| `svcmon-hub-@VERSION@.jar` | The hub, with the dashboard inside. Needs Java 21 or newer: `java -jar svcmon-hub-@VERSION@.jar`. |
| `svcmon-hub-@VERSION@-windows-x64.zip` | The same jar with the Windows service wrapper (WinSW) and the installer. |
| `svcmon-hub-@VERSION@-linux.tar.gz` | The same jar with the systemd installer. |
| `svcmon-agent-@VERSION@-<os>-<cpu>.tar.gz` | The agent and command line for `linux-amd64`, `linux-arm64`, `darwin-amd64`, `darwin-arm64` and `freebsd-amd64`: a folder holding the program `svcmon`, one self-contained file ready to run, with `LICENSE` and `NOTICE`. |
| `svcmon-agent-@VERSION@-windows-<cpu>.exe` | The same for `windows-amd64` and `windows-arm64`: the program itself, to rename `svcmon.exe`. |
| `service-monitor-ui-@VERSION@-dist.zip` | The dashboard alone, for hosting it on another web server. The hub jar already has it inside. |
| `SHA256SUMS` | SHA-256 of every file above. |

## Check a download

```bash
sha256sum --check --ignore-missing SHA256SUMS      # Linux
shasum -a 256 --check --ignore-missing SHA256SUMS   # macOS
```

```powershell
(Get-FileHash .\svcmon-hub-@VERSION@-windows-x64.zip -Algorithm SHA256).Hash   # compare with the line in SHA256SUMS
```
