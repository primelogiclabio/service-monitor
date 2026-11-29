# Service Monitor: stack, licences, data and trust

This document is for anyone deciding whether to run Service Monitor, or who has been asked to approve it. It says in plain words what the software is built from, whether any of it needs a paid licence, what data it handles, who it talks to, and what it installs or downloads. For how the pieces work together see `service-monitor-stack-guide.md`.

**How to read it.** Everything here comes from reading the source and build files of the hub (`main` at `1630d17`) and the dashboard (`main` at `1ae864d`) on 2026-10-25, and from running the programs; the parts about sign-in with an identity provider were added on 2026-10-31 from the change that built it, and those about who made a token and who it acts for, HTTP checks that do not sign in, and the encryption of stored secrets on 2026-11-01, and those about maintenance windows on 2026-11-07, from the changes that built them. Where it says "none found", that means a search of the source found none; the code is open, so you can repeat the search (section 9). This is a description of the software, not a legal opinion and not an independent audit.

## 1. At a glance

| Question | Answer |
|---|---|
| Does it need a paid licence or an account with anyone? | No. The project is Apache-2.0 and every library it uses is open source. You do need a Java 21 or newer runtime for the hub, which you choose and supply (free builds exist). There is no registration, licence key or licence server |
| Does it send usage data, analytics or crash reports to its authors or anyone else? | None found. There is no telemetry, analytics, tracking or "phone home" code in the hub, the agent or the dashboard |
| Does it update itself? | No. Nothing downloads or applies an update; you install new versions yourself |
| Does it download anything while it runs? | No. The hub and agent make only the connections listed in section 5 |
| Does it download anything when you install it? | One case: the Windows hub installer fetches the service wrapper WinSW from GitHub only when you have not supplied a copy, and refuses it unless it matches a pinned SHA-256 (section 6). Nothing else |
| What does it install on a server? | The agent registers itself as a service when an admin runs `svcmon agent install`; the hub installers register the hub the same way. No package manager is used and no other software is added |
| What data does it keep? | Names and settings of what you chose to monitor, and the results of those checks for 30 days (section 4). About the people who use it: their user name and role (and, for those who sign in with an identity provider, which account at the provider they are), and an audit of sign-ins (30 days) and changes (365 days) with user names and network addresses. Nothing more |
| Who receives data from it? | Only the alert channels you configure, and the identity provider if you set one up (section 5) |
| Does a monitored server open a port for it? | No. Agents only connect out |
| Has it been independently audited? | No |

## 2. What it is made of

| Piece | Built with | Notes |
|---|---|---|
| The hub | Java 21, Spring Boot 4.1.2, Maven. SQLite for storage, Flyway for database changes | A jar of about 37 MB that runs on any Java 21 or newer runtime. It serves the API, the optional dashboard files and a live WebSocket |
| The agent and the CLI | Go 1.27.3. One program, `svcmon`, about 12 MB | No runtime needed on the monitored server. Builds for Windows, Linux and macOS |
| The dashboard | Svelte 5, Vite 6, uPlot, Node.js 20 or newer to build | Plain static files once built. Node is not needed to run it |
| Optional | An identity provider (OpenID Connect: Keycloak, Entra ID, Okta, Auth0 and others) that the hub signs people in with; or a sign-in gateway in front of the hub, such as Keycloak with nginx, used as a gate only (the hub never talks to it); a load balancer for TLS | Not part of this project; you run them yourself if you want them |

## 3. Licences

**The project itself** is licensed under the Apache License 2.0 (`LICENSE`), for the hub, agent and dashboard repositories alike.

**Nothing needs a paid licence.** The hub jar contains 59 libraries. Their licences, read from each library's own build file:

| Licence | Count | Examples |
|---|---|---|
| Apache License 2.0 | 48 | Spring Boot and Spring Framework, Tomcat, Jackson, Flyway, `sqlite-jdbc`, Nimbus OAuth 2.0 SDK and Nimbus JOSE+JWT (sign-in with an identity provider) and what they bring (`json-smart`, `content-type`, `lang-tag`, `jcip-annotations`) |
| MIT | 2 | SLF4J and its JUL bridge |
| BSD 3-clause | 1 | ASM, which `json-smart` uses |
| Eclipse Public License 2.0 (Logback also offers LGPL 2.1) | 2 | Logback |
| EPL 2.0 or GPL 2 with the Classpath Exception, and the Eclipse Distribution License (BSD-style) | 5 | Jakarta Mail and Angus Mail, Jakarta Activation and its Angus implementation, Jakarta Annotations |

One entry, Spring Boot's own `jarmode-tools`, has no build file in the local cache; it ships with Spring Boot, which is Apache-2.0. SQLite itself is in the public domain, and the Java driver that carries it is Apache-2.0.

**The agent** compiles in a few small Go modules, all open source:

| Module | Licence | Built into |
|---|---|---|
| `gopsutil` v4.26.9 | BSD | All platforms |
| `pro-bing` v0.9.1 | MIT | All platforms |
| `golang.org/x/sys`, `x/net`, `x/sync` | BSD-style (Go authors) | All platforms |
| `google/uuid` v1.6.0 | BSD | All platforms |
| `go-winio` v0.6.4, `go-ole` v1.2.6, `wmi` v1.2.4 | MIT | Windows only |
| `tklauser/go-sysconf` v0.4.0 | BSD 3-clause | Linux and macOS |
| `tklauser/numcpus` v0.12.0 | Apache-2.0 | Linux only |
| `ebitengine/purego` v0.11.1 | Apache-2.0 | macOS only |

**The dashboard** ships its own code plus Svelte's small runtime and uPlot, both MIT. Vite, Vitest and the Svelte compiler are used to build and test it and are not part of what runs.

**WinSW** (MIT) is the wrapper that turns the hub jar into a Windows service. It is not stored in the repository; its licence text is kept in `hub/service/windows/WinSW-LICENSE.txt` and in `NOTICE`.

**The Java runtime** is the one thing you supply. The project does not bundle or require a particular vendor. Open-source builds such as Eclipse Temurin are available at no cost; whichever you choose, read that vendor's terms.

The copyleft-style licences above (Logback, Jakarta Mail) apply to those libraries themselves and are used unmodified. Running the hub does not ask you to publish anything. If you redistribute a modified copy of those libraries, their own terms apply. This is not legal advice.

## 4. What data it handles

### What an agent sends to the hub

| Data | When | Notes |
|---|---|---|
| Server name (by default the host name), optional cluster name | Once, when registering | You can choose the name with `--name` |
| Operating system description (for example "Microsoft Windows 11 Home 26H2 (amd64)") and the agent version | Registering and with each report | Shown on the server's page |
| Each check's result: status, response time or percentage, a short message (at most 500 characters), a time stamp | Every time a check runs | Messages are short facts such as `HTTP 200`, `running, up 29m, 0 restart(s)` or `C:\ 61.3% used` |
| A heartbeat | About every 30 seconds | An empty report |
| The checks this server declares: type, target, settings, interval (and any HTTP headers) | Only if a `checks.json` sits beside `agent.json`: at start-up and when the file changes | Not sent when the hub has `svcmon.agent-declared-checks: false`; the hub then refuses it |
| A request to hold back this server's alerts for a while (a maintenance window): how many minutes, an optional reason, whether it may end early | Only when someone runs `svcmon agent maintenance` on the server, before a restart | Refused when the hub has `svcmon.maintenance.agent-allowed: false`; at most `svcmon.maintenance.agent-max-minutes` (60). The reason is shown on the dashboard, never sent in alerts or written to the audit |

The hub also sees the network address a request came from. It does not store that with servers or results; it appears in the log lines for rejected requests and sign-ins.

### What an agent reads on the server

Only what a check someone listed needs (an admin in the hub, or the person setting up the server in its `checks.json`), and nothing is discovered on its own. The commands that list what exists (`svcmon agent services`, `svcmon agent containers`) print to the terminal and send nothing.

| Check | What is read |
|---|---|
| CPU, memory, disk | Overall percentages for the named volume or path. No file names or contents |
| Service | Whether the named Windows service, systemd unit or launchd job is running |
| Container | The named container's state, health, image name, uptime and restart count, asked of the local Docker or Podman with read-only requests. Its environment variables, mounts and labels are never read into a message |
| HTTP, TCP, ping | Whether the address answers, how fast, the status code, and (HTTP) a keyword in the body, which is checked in memory and not kept. For https addresses, the certificate's expiry date |

### What an agent keeps on the server

Beside the program, next to `agent.json` (the hub address and the agent's token). The files the agent or `svcmon agent check` writes are readable only by the owner, or on Windows by SYSTEM, Administrators and the account that wrote them:

- `checks.json`, only if someone makes one, by hand or with `svcmon agent check add`: the checks this server declares.
- `assigned.json`, written by the running agent: the check list the hub last gave it (targets, settings and intervals, but not the HTTP headers set on those checks: their values stay in the agent's memory, and a check with headers waits for the hub). An agent that is started while the hub cannot be reached runs that list instead of waiting. It is rewritten when the list changes and can be deleted at any time.
- `agent.log`, when it runs as a service (see Logs below).

### What the hub stores

In one SQLite file in its data folder:

- the servers (name, cluster, operating system text, agent version, last seen) and the checks (type, target, settings, interval; HTTP header values encrypted, see below);
- every check result for 30 days (`svcmon.retention-days`), then it is deleted;
- API tokens, as SHA-256 fingerprints only, never the tokens themselves, each with its name, who made it (a user name, an API token's name, the join key or enrollment token an agent registered with, or the hub) and, for a token a person made, the hub user it acts for;
- alert channels, including their secrets, which are encrypted: webhook and Slack or Discord addresses, webhook header values, signing secrets and the SMTP password;
- each server's open maintenance window, while it is open: when it opened and ends, who opened it (a user name, an API token's name, or the server's own agent), the optional reason, and how the server's agent and checks stood when it opened (to alert, as it ends, about anything not back); deleted when the window ends;
- the users: name, role, password as a salted PBKDF2 hash, when they last signed in and changed their password; for someone who signs in with an identity provider, no password but the provider's issuer and the person's subject there (an opaque id), which link the hub user to that account;
- while someone is signed in: a SHA-256 fingerprint of their cookie, how they signed in (password or identity provider), the client address, the browser's own description of itself (user agent) and the times; deleted when the sign-in ends;
- the audit, which administrators read in Settings > Activity. Sign-ins are kept 30 days (`svcmon.audit.sign-in-days`): signing in and out, failed attempts with the reason, refusals for too many attempts or for coming from outside, and password changes and resets. Changes are kept 365 days (`svcmon.audit.change-days`): every other POST, PUT, PATCH or DELETE a person sends, each agent that registers, and each maintenance window an agent opens or ends or the hub ends itself. An event holds the time, the user name or API token name (a name nobody has is written as "unknown", since it may be a mistyped password), the client address, inside or outside, what was called (such as `DELETE /api/v1/checks/{id}`), the id or user name it was about, and how it ended. It never holds a request body, a password, a token or a cookie.

Beside the database, not in it: `secrets-key.json`, the key (AES, 256 bits) the hub encrypts those secrets with. It is made by the hub at its first start, readable only by the hub's account on Linux and macOS (on Windows the data folder's permissions protect it), and never leaves the hub; `svcmon.secrets.key-file` keeps it in another place you choose instead.

Also beside the database, and only when sign-in with an identity provider is set up: `oidc-key.json`, the hub's own key pair, with which it proves who it is to the provider. It is made by the hub, readable only by the hub's account on Linux and macOS (on Windows the data folder's permissions protect it), and its private half never leaves the hub. If you give the hub a pair of your own instead (`svcmon.oidc.private-key-file` and `certificate-file`, as made by signing-keys-tool), it makes no key, reads those two files where you keep them, copies them nowhere, and warns on Linux and macOS when the private key can be read by other accounts. While a sign-in with the provider is under way (at most 10 minutes) the hub also holds that sign-in's random state, nonce and PKCE verifier in memory. It keeps none of the tokens the provider sends.

### What it does not collect

Files or their contents, documents, passwords or keys of your systems, environment variables, process lists, network traffic, screenshots, location, or anything about the people who use the dashboard beyond their user name and role, the sign-in details and the audit above, and the names in the hub's log. There are no user profiles and no advertising or tracking identifiers.

### In the browser

The sign-in is one cookie the hub sets (`svcmon`, or `__Host-svcmon` over HTTPS). It is strictly necessary, holds only a random value, cannot be read by the page (HttpOnly), is sent to the hub alone and goes away when the browser closes. While someone signs in with an identity provider there is a second one (`svcmon-oidc`, or `__Host-svcmon-oidc`) with another random value, which ties the sign-in to that browser; it lasts at most 10 minutes and is removed when the provider sends the browser back. The dashboard keeps nothing secret in the browser's own storage, only the theme and which help panels are open. It makes no requests except to the hub it was served from (or the sign-in proxy on the same site) and loads no fonts, scripts or images from other sites; signing in with an identity provider sends the browser to that provider's own sign-in page and back.

### Logs

The hub's log records start-up facts (address, database path, the names and types of checks), sign-ins and refused requests with the client address and user name, and failures. By design it does not write tokens, alert addresses or check targets (the start-up summary has a test for exactly that). The agent's log (`agent.log` beside the program when it runs as a service) records what it fetched and sent, by name and count.

## 5. Who it connects to

| From | To | Why |
|---|---|---|
| Agent | Your hub (the address you give it) | Register, fetch its check list, send results. Plain HTTP unless you put TLS in front |
| Agent | The addresses of the HTTP, TCP and ping checks you listed | To run those checks from the server's side |
| Agent | The local Docker or Podman, through a local socket or Windows named pipe | Container checks. Nothing leaves the machine |
| Hub | The addresses of hub-run HTTP, TCP and ping checks you listed (ping uses the operating system's `ping` command) | To run those checks |
| Hub | The alert channels you set up: webhook, Slack and Discord addresses, or your SMTP server | To send alerts. The text sent includes the check name, status, message, server name and the check's target address |
| Hub | Your identity provider, only if you set one up (`svcmon.oidc.issuer`) | To read its discovery document and published keys, and to finish a sign-in at its token endpoint: it sends the code the person came back with, the hub's client id and a short proof signed with the hub's private key (the key itself never leaves the hub), and receives the person's ID token |
| Browser | The hub | The dashboard's data and live updates |
| Browser | Your identity provider | Its sign-in page, when the person signs in with it, and its sign-out page |
| Your identity provider | The hub's `GET /api/v1/oidc/jwks`, if you give it that address | To fetch the hub's public key |

Nothing else was found. In particular there is no connection to the project's authors, to a licence service, to an update server or to an analytics service.

Inbound: only the hub accepts connections (one port, 8080 by default). Monitored servers open nothing for the monitor.

## 6. What it installs, downloads or changes

**Running the hub or the agent** installs nothing and downloads nothing. There is no self-update.

**Installing the agent** (`svcmon agent install`, which needs an administrator or root) does these things, and only these:

- saves `agent.json` (the hub address and the agent's own token) beside the program, readable only by the owner, or on Windows by SYSTEM, Administrators and the installing user;
- registers a service: a Windows service, a systemd unit file, or a macOS launchd file;
- runs the system's own service tools to do so (`systemctl`, `launchctl`, `icacls`).

The agent runs as the Windows `LocalSystem` account and, on Linux, as root with `NoNewPrivileges` set and the single extra capability needed to send pings. It needs that to read service states and, for containers, the Docker socket. Removing it is `svcmon agent uninstall`.

**Installing the hub as a service** runs the scripts in `hub/service/`. Both can first be run with a dry-run switch that prints every step and changes nothing. They create an unprivileged account for the hub (a virtual account on Windows, a system user on Linux), register the service, lock the program and data folders to that account and administrators, and wait for the hub to answer on its own local address. They do not change the firewall and they use no package manager.

**The one download:** the Windows installer needs the service wrapper WinSW 2.12.0. It uses, in order, the copy you pass with `-WinSWPath`, a copy beside the script, and only then downloads it from the project's GitHub releases page. Whichever it uses must match the SHA-256 written in the script; a mismatch stops the install. The Windows hub package (in each release, or built by the manually started "Windows hub package" workflow) already contains the copy, so installing from it downloads nothing.

**Release files.** A release on the project's GitHub page (made by the Release workflow from a tag, published by a person) holds the hub jar with the dashboard inside, a Windows service zip (the same jar with the installer and the WinSW copy above), a Linux tarball (the jar with the installer), the agent and command line for seven platforms, the dashboard alone, and a `SHA256SUMS` file. You download them yourself from that page; nothing in the software does. **Nothing is code-signed** (no certificate, so Windows and macOS may warn about an unknown publisher). The checksums show that a file arrived intact, not who made it, so each file of a release also has a **build provenance attestation**: a record, signed with the workflow run's identity and kept on GitHub and in Sigstore's public log, that this project's release workflow built it from a given commit. `gh attestation verify <file> --repo primelogiclabio/service-monitor` checks it. A rehearsal run makes none. Each release jar is started once by the workflow, and the start-up checks its version, the dashboard inside it and its settings template, before the draft is made. When a person publishes the release, a second workflow copies the hub jar, unchanged, to the project's Maven repository at `https://repo.primelogiclab.io/releases` (`io.primelogiclab.tools:svcmon-hub`), after checking it against `SHA256SUMS` and its attestation, so both hold for that copy too. Nothing in the software downloads from there either.

**When you build from source** your build tools download libraries: Maven from Maven Central for the hub, the Go module proxy for the agent, the npm registry for the dashboard. That is the normal way these tools work and it happens on the machine that builds, not where the hub or agent runs.

## 7. How secrets are protected, and where they are not

Protected:

- API tokens are stored only as SHA-256 fingerprints, shown once when created.
- Alert channel secrets are masked in every API answer, and an update that sends the masked value back keeps the stored one.
- Alert channel secrets and HTTP check header values are stored encrypted (AES-256-GCM) with a key the hub makes and keeps in a file of its own, so a copy or dump of the database alone gives none of them away.
- HTTP check header values (often an API token) are masked in every API answer in the same way. Only the agent that runs the check gets them, and it keeps them in memory, not on disk.
- HTTP checks do not sign in, so a check's URL cannot hold a user name or password: the hub refuses one, and removes any stored before when it is upgraded.
- Users' passwords are stored only as salted PBKDF2-HMAC-SHA256 hashes. Sign-in attempts are throttled per address, per account and in total, separately for the internal network and the outside. A sign-in ends after a set time, when unused, and at once on a password change, reset, role change or disabled account.
- A sign-in gateway in front of the hub is a gate only: the hub takes no identity from it, neither a token nor a header, so a gate that is bypassed or misconfigured still leaves the hub's own sign-in in place.
- Sign-in with an identity provider is run by the hub itself, with the one provider you configure: the ID token's signature, issuer, audience, expiry and nonce are checked, the sign-in is tied to the browser that started it, and the person's hub account is linked to their account at the provider, never matched by name. The hub proves who it is to the provider with its own key pair rather than a client secret, so no shared secret is stored anywhere; a provider that only takes a secret is given one through a file, which is never a setting.
- By default only people on the internal network may use the hub. From outside, the command line's API tokens and the initial password never work, and signed-in users only when you set `svcmon.access.allow-outside: true`, and then over HTTPS only; a hub with an identity provider takes only the provider's sign-in from outside. Where a request comes from can refuse it, never let it in. Agents are not affected.
- Names and messages from agents are treated as untrusted: Slack markup is escaped, Discord mentions are off, mail headers cannot be injected, and the HTML in alert emails has no scripts, images or tracking.
- Strict settings: an unknown setting is an error, so a typo does not silently weaken something.

Things to know and handle yourself:

- **The key to the stored secrets sits beside the database by default.** Someone who can read the whole data folder, or a backup of it, can read the secrets too. Keep the folder and any backup of it readable only by the hub's account and administrators (the installers do this for the folders they create); to keep the key out of the database's backups, put it elsewhere with `svcmon.secrets.key-file`. Without the key the secrets cannot be read, so keep a copy of it: a hub that cannot open what is stored refuses to start.
- **The hub's key for the identity provider is not encrypted at rest.** `oidc-key.json` in the data folder, or the private key file you gave it, is protected by file permissions, like the database; the hub needs it without a password. Someone who reads it can act as the hub's client at the provider; with only the code flow allowed for that client, as the reference sets it up, they still need a person's sign-in there to get anyone's identity. If it may have leaked, run `oidc rotate-key`, or make a new pair with signing-keys-tool for a pair of your own, and give the provider the new public key or certificate.
- **A check's address and other settings are not masked.** Apart from HTTP header values, a check's address and settings are shown to anyone holding a read token, and the address appears in alert messages. Everything, header values included, is sent to the agent that runs the check, which keeps the header values in memory only, not in its `assigned.json`; in the database they are encrypted like the alert channel secrets. Never put a token in a check's URL, such as in its query string: only a login before the host is refused.
- **Inside or outside is decided from the address your proxy forwards.** A load balancer or nginx in front of the hub must send `X-Forwarded-For` and `X-Forwarded-Proto`. One that does not makes every request look as if it came from the proxy, which is inside unless you list it in `svcmon.access.public-proxies`. The reference shows how to set this up and how to check it from outside.
- **Agent to hub traffic is plain HTTP inside your network** by design (TLS ends at your load balancer). Anyone who can read that network can see the bearer tokens. Firewall the hub's port to the load balancer and the internal networks.
- **A new hub has the administrator `admin` with the password `admin`** (unless you set others). That password works only from the internal network and must be changed at the first sign-in: do that before anything else. The first start also prints an admin token for the CLI in its log; read it once and keep the log folder restricted.
- **The agent is powerful by nature.** It runs with high privileges to read service states and the container socket. A container socket is as powerful as root, so the agent only sends read requests to it.
- **A stolen agent token** can report results for that one server and, unless you set `svcmon.agent-declared-checks: false`, declare checks for that server (only its own, only ones that run on the agent, at most 200). Revoke the token to stop it.

## 8. Limits of this statement

- It has not been reviewed by an independent party, and this repository has no separate security-reporting process yet.
- Sign-in with an identity provider has been tested against a stand-in provider and against Keycloak 26.8.1 on the same machine, not yet against Entra ID or other providers.
- The macOS agent installer and service checks have never run on a real Mac. Container checks and agent-declared checks have run against Docker Desktop on Windows but not yet as an installed service, on Linux or against Podman.
- The licence information for libraries comes from their published build files and licence files; check them again when you update a dependency.
- Counts and versions will change as the code does. The date at the top says when they were checked.

## 9. Check it yourself

| To see | Do this |
|---|---|
| Every outbound connection in the hub | Search `hub/src/main/java` for `HttpClient`, `Socket`, `URL` and `ProcessBuilder`. They are the alert senders, the check runners, the mail sender and the `ping` command, plus the identity provider client in `oidc/ProviderClient.java`, which connects through the Nimbus library to the provider's addresses only |
| Every outbound connection in the agent | Search `agent` for `http.Client`, `net.Dial` and `exec.Command`. They are the hub client, the check runners, the local container socket and the service tools |
| Telemetry | Search for `telemetry`, `analytics`, `tracking` and `beacon`; the only hit is a comment saying alert emails have none |
| What the dashboard requests | Open the browser's network panel while using it: every request goes to the hub. Or search `dist/` for `http`; only error-message links to svelte.dev appear, as text |
| The libraries in the hub | `jar tf hub/target/svcmon-hub-0.1.0-SNAPSHOT.jar` and look under `BOOT-INF/lib` |
| The modules in the agent | `go version -m svcmon` |
| The WinSW pin | Read `$WinSWSha256` in `hub/service/windows/install.ps1` and compare it with the release on https://github.com/winsw/winsw |
| What a running hub or agent connects to | Watch its connections with `netstat -ano` (Windows) or `ss -tnp` (Linux) |
| What an install would change | Run the installer with `-DryRun` (Windows) or `--dry-run` (Linux) |

## 10. References

**Project**

- Main repository: https://github.com/primelogiclabio/service-monitor (licence in `LICENSE`, third-party notice in `NOTICE`, front page in `README.md`, user guide in `docs/service-monitor-reference.md`, design in `docs/service-monitor-design.md`)
- Dashboard repository: https://github.com/primelogiclabio/service-monitor-ui
- The companion explainer: `docs/service-monitor-stack-guide.md`

**Licences**

- Apache License 2.0: https://www.apache.org/licenses/LICENSE-2.0
- MIT: https://opensource.org/license/mit
- BSD 3-clause: https://opensource.org/license/bsd-3-clause
- Eclipse Public License 2.0: https://www.eclipse.org/legal/epl-2.0/
- Eclipse Distribution License 1.0: https://www.eclipse.org/org/documents/edl-v10.php
- GNU LGPL 2.1: https://opensource.org/license/lgpl-2-1
- GNU GPL 2.0: https://opensource.org/license/gpl-2-0 , with the Classpath Exception: https://openjdk.org/legal/gplv2+ce.html
- SQLite's public-domain statement: https://www.sqlite.org/copyright.html

**Components named above**

- Spring Boot: https://spring.io/projects/spring-boot
- SQLite JDBC driver: https://github.com/xerial/sqlite-jdbc
- Flyway: https://github.com/flyway/flyway
- Angus Mail: https://eclipse-ee4j.github.io/angus-mail/
- gopsutil: https://github.com/shirou/gopsutil
- pro-bing: https://github.com/prometheus-community/pro-bing
- go-winio: https://github.com/microsoft/go-winio
- Svelte: https://svelte.dev
- Vite: https://vite.dev
- uPlot: https://github.com/leeoniya/uPlot
- WinSW (the one thing the installer may download): https://github.com/winsw/winsw
- Eclipse Temurin, one free Java runtime: https://adoptium.net/
- Keycloak, the sign-in provider tried as a gateway in front of the hub: https://www.keycloak.org
