# Service Monitor: Reference

Everything the [README](../README.md) leaves out: what is built and how far it has been tried, running and upgrading the hub, signing in, adding servers and checks, alerts, maintenance windows, the API and every setting. The design is explained in [service-monitor-design.md](service-monitor-design.md), the technology in [service-monitor-stack-guide.md](service-monitor-stack-guide.md), and what the software does with data and the network in [service-monitor-trust-policy.md](service-monitor-trust-policy.md).

## Status (v0.2)

| Piece | State |
|---|---|
| Hub: scheduler, SQLite, REST API, tokens, HTTP/TCP/ping checks, roll-up status, alerts | Built and tested; logs a start-up summary with its address and what it watches |
| Agent (`svcmon agent run`): service, container, CPU, memory, disk, plus HTTP/TCP/ping from the server's side | Built; unit tests and a run against a real hub on Windows 11. The container check has been run by hand against Docker Desktop on Windows (the lister) and in tests against a stand-in for the runtime's API; not yet as an installed service, on Linux or against Podman |
| CLI (`svcmon status`, `check`, `token`, ...) | Built, same binary as the agent |
| Checks declared by the agent (`checks.json` beside `agent.json`) | Built, on by default. Hub and agent tests, and a run of `svcmon agent declare` and `run --once` against a throwaway hub and Docker Desktop on Windows; not yet on an installed service. The dashboard tags such a check "Agent file" and only lets it be switched off |
| Agent service install (`svcmon agent install`: Windows service, systemd unit, macOS launchd plist) | Built. The Windows service install and the Linux systemd install (Ubuntu 26.04) have run for real; the macOS launchd one is only compiled |
| Hub service install (`hub/service/`: WinSW on Windows, systemd on Linux), with `--dry-run` and folders of your choice | Built. CI dry-runs it on every pull request; a manually started workflow does the real install, upgrade and uninstall on Ubuntu and Windows runners; every release also publishes a Windows package with the jar and WinSW, so the install needs no download, and a Linux tarball. No macOS installer |
| Alert channels | Webhook (optionally signed), Slack, Discord and email (HTML with a plain-text part, or plain text only), plus an alert when an agent goes silent; managed in the dashboard (Settings, Alerts), through the API and with `svcmon alert` |
| People's sign-in: users (administrator or read-only), cookie sessions, forced change of a first password, Settings screen, `users reset` | Built: hub and dashboard tests, and a run of both together on a throwaway hub. In the 0.1.0 release and running on a Linux server (in Docker); a sign-in gateway in front is only a gate. See the [sign-in and access plan](https://github.com/primelogiclabio/service-monitor/blob/main/docs/service-monitor-signin-plan.md) |
| Sign-in with an identity provider (`svcmon.oidc.*`): OpenID Connect run by the hub, provider roles mapped to hub roles, no client secret | Built: hub and dashboard tests against a stand-in provider on the same machine, a run of both together in a browser, and a whole sign-in against Keycloak 26.8.1 on the same machine. In the 0.2.0 release, where Keycloak refuses the hub's proof (`400 invalid_client`; fixed after 0.2.0). Not yet tried with Entra ID or other providers |
| Web UI | Built in its own repository, [service-monitor-ui](https://github.com/primelogiclabio/service-monitor-ui); the hub serves it from inside its jar when built with it, or from a folder (`svcmon.ui-dir`), or it is allowed from another address (`svcmon.cors-allowed-origins`) |
| Internal-only access (`svcmon.access.*`): people outside the internal network refused by default, or let in over HTTPS only | Built: hub and dashboard tests, and a run against a throwaway hub. In 0.1.0 and running on a Linux server, where visitors from outside over IPv4 and IPv6 were refused |
| Audit of sign-ins and changes (Settings > Activity, `GET /api/v1/audit`) | Built: hub and dashboard tests, and a run against a throwaway hub. In 0.1.0 and running on a Linux server |
| API tokens that record who made them, and act for that person (suspended, read-only or revoked with them) | Built: hub and dashboard tests, and a run against a throwaway hub. In the 0.3.0 release |
| Stored secrets encrypted with the hub's own key (`secrets-key.json`; `secrets status`, `rotate-key`, `forget-unreadable`) | Built: hub tests, and an upgrade from 0.2.3 tried on throwaway hubs. In the 0.3.0 release |
| Maintenance windows: a server's alerts held back while it is restarted (`svcmon maintenance`, `svcmon agent maintenance`, the dashboard) | Built: hub, CLI and dashboard tests, and a run against a throwaway hub with a real agent; the dashboard's dialog and banner not yet seen in a browser. In the 0.3.0 release |
| Multi-hub console | Not started |

## Deployment model

TLS is terminated at your load balancer; only the hub is exposed. The hub speaks plain HTTP on port 8080. Agents, the CLI inside the network, and any future console talk to it over the internal network. Firewall the hub port to the load balancer and the internal ranges, have the load balancer set or append `X-Forwarded-For` and set `X-Forwarded-Proto` (never pass the client's own on), and optionally block `/api/v1/agent/*` from outside. The hub trusts `X-Forwarded-*` from private-range proxies (`server.forward-headers-strategy: native`; set `server.tomcat.remoteip.internal-proxies` to narrow that to your load balancers, or if yours is elsewhere), so it knows each client's real address: the logs show it, and by default people outside the internal network are refused (see "Access from outside the internal network"). Use `GET /api/v1/health` for load balancer health checks.

## Run the hub

The hub is one jar and needs Java 21 or newer. Run it and it starts: no installer, no other file.

```bash
java -jar svcmon-hub-<version>.jar init    # optional: writes application.yml with every setting at its default, commented out
java -jar svcmon-hub-<version>.jar         # starts the hub; it reads application.yml from this folder
```

`init` takes a folder (`init /etc/svcmon`), refuses to replace an existing file unless you add `--force`, and `--stdout` prints the template instead. Everything the hub can be set to is in that one file, including how the dashboard signs people in (no file inside the jar is ever edited). A wrong or unknown value stops the hub at start-up, before it touches the database, with a message that names it and where it came from (file and line, or the command line). Environment variables are not checked, because the CLI's `SVCMON_HUB` and `SVCMON_TOKEN` may be set on the same machine. Any setting can also be passed as `--svcmon.<name>=<value>`.

To build the jar from source: `cd hub; mvn package`, then `java -jar target/svcmon-hub-0.1.0-SNAPSHOT.jar`. That jar has no dashboard inside unless you add one (see "Host the web UI").

On first start the hub creates `./data/svcmon.db` and prints an admin token once; only its hash is stored. To get a new one later start with `--svcmon.new-admin-token=true`; to choose your own set `svcmon.bootstrap-admin-token` (32+ characters) on a fresh database.

When it is ready the hub logs one summary: the address it listens on, the database file, whether the dashboard and CORS are on, the enabled alert channels, and what it watches (checks by type, which the hub runs and which agents run, and each enrolled server with its checks). It names things but never prints check targets, alert settings or tokens.

```text
Service Monitor hub 0.1.0 is ready
  URL:       http://localhost:8080, http://hub01:8080 (plain HTTP; TLS belongs on the load balancer)
  Database:  /var/lib/svcmon-hub/svcmon.db
  Dashboard: served from inside the hub jar (svcmon.ui-dir would use a folder instead)
  CORS:      off
  Alerts:    1 enabled of 1: ops-slack (SLACK)
  Watching:  4 check(s) (HTTP 1, TCP 1, SERVICE 1, CPU 1): 2 run by the hub, 2 by agents on 1 enrolled server(s)
  Hub checks:
    HTTP  Website
    TCP  db-port
  Servers:
    web01 [prod]: 2 check(s): IIS (SERVICE), cpu (CPU)
```

### Run the hub as a service

To start at boot and restart after a crash, install it as a systemd service (Linux) or a Windows service through [WinSW](https://github.com/winsw/winsw) (the Windows package includes it, so that install needs no download), and remove it again with one command each. Add `--dry-run` (`-DryRun` on Windows) to see exactly what the install would do first, change the port with `--port` (`-Port`), choose the folders with `--install-dir`, `--config-dir` and `--data-dir` (`-InstallDir` and `-DataDir`), and accept or cancel at the prompt. See [hub/service/README.md](../hub/service/README.md).

```bash
sudo hub/service/linux/install.sh        # prints the admin token once
```

```powershell
powershell -ExecutionPolicy Bypass -File hub\service\windows\install.ps1
```

## Host the web UI

The dashboard lives in its own repository, [service-monitor-ui](https://github.com/primelogiclabio/service-monitor-ui). Choose one of:

1. **Inside the hub jar.** A jar built with the dashboard serves it at the hub's address with no setting at all: open the address in a browser and sign in with a user name and password (see "Users and sign-in"). Nothing in it needs editing. To build such a jar yourself: build the dashboard (`npm run build` in its repository), copy its `dist` folder to `hub/src/main/resources/ui`, then `cd hub; mvn package` (that folder is ignored by git). `svcmon.ui-enabled: false` makes the hub serve no dashboard, only the API.
2. **From a folder.** Start the hub with `--svcmon.ui-dir=/path/to/service-monitor-ui/dist` to serve that build instead of, or without, the one inside the jar. The folder's own `config.json` is read too; it holds no settings now (see the dashboard's README). The files are public; the API still needs a sign-in or a token.
3. **Host it elsewhere**, for example a static file server: the dashboard then has to reach the hub under its own address, so put both behind one site and send `/api/` to the hub (a reverse proxy rule). The sign-in cookie never works across sites, which is deliberate. `svcmon.cors-allowed-origins` (exact origins such as `https://dashboard.example.com`; `*`, paths and trailing slashes are refused and stop the hub from starting) only lets other sites' scripts call the API with a token.

CORS is off unless origins are listed. When on, only those origins may call `/api/` from a browser, with the `Authorization`, `Content-Type` and `Accept` headers, never with cookies; requests without an `Origin` header (the CLI, agents, scripts) are unaffected. Every response carries `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY` and `Referrer-Policy: no-referrer`.

## Behind a sign-in gateway

A hub that signs people in with an identity provider itself (see "Sign-in with an identity provider") needs no gateway; this section is for a hub without one. A gateway in front of the hub, such as Keycloak with nginx and a small session service, is a gate and nothing more. It lets a browser through to the hub, and the person then signs in with their account on the hub. The hub never takes an identity from the gateway, neither a token nor a header, so a gate that is misconfigured or bypassed still leaves the hub's own sign-in in place. People outside the internal network also need `svcmon.access.allow-outside: true` (see "Access from outside the internal network").

What the gate must do (nginx with `auth_request`):

- **Leave agents and probes alone:** never gate `/api/v1/agent/` and `/api/v1/health`, so servers keep reporting while the sign-in provider is down.
- **Gate everything else:** pages, `/api/` and the live view. A page without a gateway sign-in is sent to the gateway's sign-in page. An API call gets 401 with `{"error":"gateway_sign_in"}` (any 401 without one of the hub's own error codes does), and the dashboard then reloads once so the gateway can ask again.
- **Pass on no identity:** add no `Authorization` header and no user headers. The hub would ignore them anyway.
- **Forward the client:** send `X-Forwarded-For` and `X-Forwarded-Proto` in every location, and check the live view's `Origin`, since a browser cannot add a header of its own to a WebSocket.

This shape was run locally against the hub, with a stand-in for the gateway:

```nginx
absolute_redirect off;                                   # keep the address and port the browser used

location /oauth2/ { proxy_pass http://gateway; }         # the gateway's sign-in and sign-out pages
location = /_gate {                                      # what auth_request asks: 2xx signed in, 401 not
    internal;
    proxy_pass              http://gateway/internal/auth;
    proxy_pass_request_body off;
    proxy_set_header        Content-Length "";
}

location /api/v1/agent/   { proxy_pass http://hub:8080; }   # never gated
location = /api/v1/health { proxy_pass http://hub:8080; }

location = /api/v1/live {
    if ($http_origin != "https://monitor.example.com") { return 403; }
    auth_request /_gate;
    error_page 401 = @api_401;
    proxy_http_version 1.1;
    proxy_set_header Upgrade    $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_pass http://hub:8080;
}
location /api/ { auth_request /_gate; error_page 401 = @api_401; proxy_pass http://hub:8080; }
location /     { auth_request /_gate; error_page 401 = @signin;  proxy_pass http://hub:8080; }

location @api_401 { default_type application/json; return 401 '{"error":"gateway_sign_in","message":"Sign in at the gateway first"}'; }
location @signin  { return 302 /oauth2/start?rd=$scheme://$http_host$request_uri; }

# In every location that proxies to the hub:
#   proxy_set_header Host              $host;
#   proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
#   proxy_set_header X-Forwarded-Proto $scheme;
```

- **Who gets past the gate** is the gateway's choice. The hub's users and roles decide the rest. Any signed-in user of the provider is enough, so a read-only hub user needs no administrator role at the provider; require a role at the gateway if you want fewer people to see the sign-in page.
- **A first or temporary password** works only from inside the network, behind the gateway too. A new user signs in the first time from inside: over the VPN, or an SSH tunnel to the hub's port.
- **Sign out** ends the hub sign-in only. The gateway's own session lasts until its sign-out page (`/oauth2/sign_out` above) or until it expires.

## Users and sign-in

People sign in to the dashboard with a user name and password. Each user is an **administrator** (`ADMIN`, may change anything) or **read-only** (`READ`, may look at everything but the user list, tokens and alert channels, and change only their own password). API tokens stay for the CLI and scripts; agents keep their own credentials. Each token records who made it (Settings > API tokens, `svcmon token list`), and a token a person made **acts for them**, since they saw its value once and may have kept it: it is suspended (403 `token_suspended`) while they are disabled, can only read while they are read-only (their join keys and enrollment tokens stop), and is revoked when they are deleted. The same goes for a token made with one of their tokens. Agents' own credentials act for nobody, so servers keep reporting. A token made with the hub's own token (`svcmon.bootstrap-admin-token`, or the one printed at the first start) acts for nobody either: make one that way when it must outlive the people who look after it. Turn user sign-in off with `svcmon.users.enabled: false` (then only API tokens work).

- **First start:** a hub without users creates the administrator `admin` (`svcmon.users.initial-admin-username`) with the password `admin` (`svcmon.users.initial-admin-password`). Both settings are used only to create that account. That password, and any temporary one an administrator gives out, works **only from the internal network** and must be changed at the first sign-in: until then the hub answers everything else with 403 `password_change_required`. The log says so at every start while an administrator still has one. A hub upgraded from the local admin account keeps that account's password, as user `admin` (or `svcmon.users.initial-admin-username`); the old `svcmon.local-admin.*` settings stop the hub with a message that names their replacements.
- **Passwords:** 12 to 128 characters, not the user name; no composition rules. Only a salted PBKDF2-HMAC-SHA256 hash (600,000 rounds) is stored; a password is never logged or returned.
- **Signing in:** `POST /api/v1/session` with `{"username", "password"}` (JSON only) sets a cookie and answers with who is signed in. Every failure gets the same 401 `wrong_credentials`, whether the name, the password or a disabled account was the problem, and takes the same time; a name nobody has is not even written to the log, as it may be a password typed into the wrong box.
- **The cookie:** `svcmon`, or `__Host-svcmon` with `Secure` over HTTPS (as the load balancer reports it in `X-Forwarded-Proto`); `HttpOnly`, `SameSite=Strict`, no `Domain`, and gone when the browser closes. The page never sees it. A request with the cookie that changes something must also send `X-Svcmon-Request: 1` and not come from another site by the browser's `Sec-Fetch-Site`, which together stop other sites' pages from using it.
- **How long:** a sign-in ends after `svcmon.sessions.max-hours` (12), or after `svcmon.sessions.idle-minutes` (60) without use. The dashboard's own refreshing (marked `X-Svcmon-Background: 1`) does not count, so a page left open is signed out too; raise `idle-minutes` for a screen that is meant to stay on the dashboard. Signing out, changing your password (your other sign-ins end and this one gets a new cookie), a password reset, a role change, disabling and deleting end sign-ins at once, the live view included.
- **Users:** administrators add users with a role (`POST /api/v1/users`), which answers with a temporary password shown once; change a role or turn an account off and on (`PATCH /api/v1/users/{id}`); give a new temporary password (`POST /api/v1/users/{id}/password-reset`); and delete (`DELETE /api/v1/users/{id}`), which revokes the tokens that act for them (the audit says how many). Names are 1 to 64 letters, digits and `. _ @ -`, unique whatever their case. Nobody can demote, disable or delete the last administrator (409 `last_admin`), or their own account (409 `own_account`, with a token that acts for them too; another administrator can).
- **Guessing:** each client address may get a password wrong 5 times in 15 minutes, each account 10 times, and all addresses together 20 times; the account and total counts are kept apart for the internal network and the outside, so guessing from outside cannot lock out the people inside. After that every attempt, even with the right password, is refused with 429 and a `Retry-After` until the oldest failure ages out. Behind a load balancer the client address is the one it forwards (see "Access from outside the internal network").
- **Lost every administrator password:** `java -jar svcmon-hub.jar users reset <name>`, run from the hub's folder (or with the hub's `--svcmon.data-dir`) as someone who may write its data folder, prints a temporary password once, turns the account back on, makes it an administrator if none is left and ends its sign-ins.

## Sign-in with an identity provider

Besides passwords, the hub can sign people in with an OpenID Connect provider: Keycloak, Microsoft Entra ID, Okta, Auth0, ZITADEL and others. The hub runs the sign-in itself, so no gateway is needed. It is meant for an organisation's own people with the right roles, not for public sign-up.

- **How it goes:** the sign-in page shows a button (`svcmon.oidc.button-label`). It sends the browser to the provider with the authorization code flow and PKCE, a state tied to this browser by a cookie that lasts 10 minutes, and a nonce; the provider sends it back to `<public-url>/api/v1/oidc/callback`. The hub swaps the code for an ID token and checks the token's signature against the provider's published keys, its issuer, audience, expiry and nonce (a shared-secret signature such as HS256 is never accepted). It then gives the browser the same cookie session as a password sign-in, with the same limits, and keeps no provider token. A sign-in that does not work comes back to the dashboard with `?signin_error=<code>`, which the page explains.
- **Roles:** `admin-role` names the provider role that makes someone a hub administrator, `read-role` (optional) the one for read-only users; someone with neither is refused, and the audit says so. The roles are read from the ID token at `roles-claim`, a dotted path: `realm_access.roles` for Keycloak's realm roles, `roles` for Entra ID's app roles, a namespaced claim added by an Action for Auth0. The role is taken again at every sign-in, and a person who has lost both roles has their sign-ins ended when they next try. The hub only learns of it then, so the tokens they made keep working until an administrator disables or deletes their hub user.
- **Users:** the first sign-in makes a hub user named from `username-claim` (`preferred_username`, else `email`, when it fits a hub name), linked to the provider's issuer and subject. It is never matched by name, so nobody becomes an existing user by having the same name at the provider: a name another user already has is refused (`username_taken`). Such a user has no password: a password reset, a password change and a role change are refused for it (409), and an administrator can still disable it, which wins over the provider. Users shows how each account signs in.
- **Where:** from inside the internal network the sign-in page offers the password form and the provider. From outside (with `svcmon.access.allow-outside: true`, over HTTPS) it offers only the provider: signing in with a password, and using a sign-in made with one, are refused there with 403 `password_inside_only`. Temporary passwords and API tokens stay inside only; agents are not affected.
- **No client secret:** the hub proves who it is to the provider with a key pair of its own (`private_key_jwt`): RSA, 3072 bits, signing with RS256 (or PS256, `signing-algorithm`). The pair is made at the first start with `svcmon.oidc` set and kept in the data folder as `oidc-key.json`, readable only by the hub's account on Linux and macOS (on Windows the data folder's permissions protect it, as they protect the database). The private key never leaves the hub. The public key is served to anyone at `GET /api/v1/oidc/jwks`: give the provider that address, or paste the key that `java -jar svcmon-hub.jar oidc key` prints. `oidc rotate-key` replaces the pair; the old key stops working at once, a provider that fetches the address picks up the new one by itself, and one that was given the key by hand needs the new one. A pair of your own with a certificate can be used instead (below). A provider that takes nothing but a client secret gets `client-auth: client-secret` with `client-secret-file`, the path of a file that holds the secret (a Docker or Kubernetes secret, a systemd credential); the secret itself is never a setting or an environment variable, and is read from the file at each sign-in.
- **Signing out** ends the hub's sign-in and, when the provider has an end-session endpoint, sends the browser there too (with `client_id` and `post_logout_redirect_uri` set to `<public-url>/`), which ends the provider's sign-in as well.
- **Seeing how it is set up:** administrators find under Settings > Sign-in the provider, the client id, how the hub signs in (with the key's id), the redirect URI and key address to give the provider, the public key, and whether the provider answered. Nothing about the provider can be changed from the dashboard. The start-up log has a `Sign-in:` line.
- **Without the provider:** the hub starts while the provider is down and asks it again when someone signs in; until then the sign-in reports it unavailable, and password sign-in from inside keeps working.
- **The address:** the provider sends people back to `svcmon.public-url`, which is therefore required. The button always starts the sign-in there, so it also works from a page opened at another address (through an SSH tunnel, say) as long as the public address can be reached.

Setting up the provider, with Keycloak as the example (other providers have the same fields under other names):

1. A client of type OpenID Connect, with client authentication on and only the standard flow (the code flow).
2. Valid redirect URI `<public-url>/api/v1/oidc/callback`, valid post-logout redirect URI `<public-url>/`.
3. Credentials: client authenticator "Signed JWT" with RS256. Keys: "Use JWKS URL" with `<public-url>/api/v1/oidc/jwks`, or the hub's internal address where Keycloak can reach it directly.
4. Advanced: PKCE method S256.
5. The roles in the ID token: a "User Realm Role" mapper on the client's dedicated scope, claim name `realm_access.roles`, multivalued, added to the ID token.

Then on the hub:

```yaml
svcmon:
  public-url: https://monitor.example.com
  access:
    allow-outside: true          # people outside sign in with the provider only
  oidc:
    issuer: https://auth.example.com/realms/main
    client-id: service-monitor
    roles-claim: realm_access.roles
    admin-role: platform-admin
    read-role: monitor-viewer    # leave it out for administrators only
```

**A key pair of your own, with a certificate.** Instead of the pair it makes, the hub can be given one made with [signing-keys-tool](https://github.com/primelogiclabio/signing-keys-tool), which writes a PKCS#8 private key and a self-signed certificate that records when the pair expires:

```bash
java -jar signing-keys-tool.jar generate --env prod --client service-monitor --bits 3072 --out keys
```

```yaml
svcmon:
  oidc:
    private-key-file: ./keys/prod/service-monitor/signing-private.pem   # PKCS#8 PEM without a password
    certificate-file: ./keys/prod/service-monitor/signing-cert.pem
```

The hub then makes no key of its own. At start-up it checks that the certificate belongs to the key and that the key has at least 2048 bits (a key with a password, or in the older PKCS#1 form, is refused with a way out), and it warns on Linux and macOS when the private key file can be read by other accounts. Its proof names the certificate by its thumbprints (`x5t#S256` and `x5t`), and `GET /api/v1/oidc/jwks` carries the certificate too (`x5c`), so a provider can match the key either way. The certificate's expiry is reported in Settings > Sign-in, in `oidc key` and in the start-up line; from 30 days before it the log warns every day, and the hub keeps working after it, because the provider decides. For a new pair, make one with the tool, put the files in place (or point the settings at them) and give the provider the new certificate; the hub picks up the changed files without a restart and keeps the old pair if the new files do not load. `oidc rotate-key` refuses for such a hub.

Entra ID takes the certificate uploaded (Certificates & secrets, upload `signing-cert.pem`), not a key fetched from an address; Auth0 takes the public key or the certificate uploaded. Keycloak and Okta can do either. Google takes only a client secret.

## Access from outside the internal network

By default only people on the internal network may use the hub. From anywhere else the API answers 403 `outside_not_allowed`. Where a request comes from never grants anything; it can only refuse. The sign-in page looks the same from everywhere and does not say beforehand whether a sign-in will be refused: someone who tries from where it is not allowed gets "Sign-in was refused. Ask an administrator if you need access.", as they would a wrong password, and over plain HTTP from outside, to open the https:// address. The page never says whether the hub counts the browser as inside or outside, nor the address it sees; signed-in people see both in Settings > Access.

| Who | From inside | From outside, `allow-outside: false` (default) | From outside, `allow-outside: true` |
|---|---|---|---|
| A user signed in with a password | Yes | No | Over HTTPS only (otherwise 403 `insecure_transport`), and not on a hub with an identity provider (403 `password_inside_only`) |
| A user signed in with the identity provider | Yes | No | Over HTTPS only, otherwise 403 `insecure_transport` |
| The initial password, or a temporary one | Yes | No | No (403 `initial_password_inside_only`) |
| An API token (the CLI, scripts) | Yes | No | No |
| Agents (`/api/v1/agent/*`) | Yes | Yes | Yes |

The live view's upgrade request is refused like any other request. `GET /api/v1/health` and the dashboard's own files are served to anyone, since they hold nothing secret.

The settings, in `application.yml` under `svcmon.access`:

- **`allow-outside`** (false): set it to true for a hub with an identity provider, whose people outside then sign in with the provider only, or for one that people reach through a gateway's sign-in, where they sign in at the gateway first and then with the hub's user name and password.
- **`internal-networks`**: IP addresses or ranges such as `10.0.0.0/8`, never names. The default is loopback (`127.0.0.0/8`, `::1/128`), `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` and `fc00::/7`. Setting it replaces the whole list, loopback included. A range of every address (`/0`) stops the start-up, and an IPv4 address written as IPv6 (`::ffff:10.0.0.1`) counts as IPv4.
- **`public-proxies`** (none): proxies that people outside come through. A request that shows up with one of these addresses is outside, so a proxy that forgot `X-Forwarded-For` is refused instead of being let in.

**How the hub knows where a request comes from.** It uses the client address Tomcat settles on after reading `X-Forwarded-For` from the right, through trusted proxies (`server.tomcat.remoteip.internal-proxies`, by default every private and loopback address). For that to hold:

- Narrow `server.tomcat.remoteip.internal-proxies` to your load balancers. It is a regular expression, such as `'10\.0\.0\.5|10\.0\.0\.6'`. Firewall the hub's port to them and to the internal network.
- Every proxy must set (`$remote_addr` in nginx) or append (`$proxy_add_x_forwarded_for`) `X-Forwarded-For`, and set `X-Forwarded-Proto`. A proxy that passes on the client's own value unchanged would let someone outside claim to be inside.
- A forged `X-Forwarded-For` sent from inside can only make a request look outside.
- nginx on the hub's own machine (Linux): give it a loopback address of its own and list that address as a public proxy. A forgotten header is then refused, while an SSH tunnel, which arrives from `127.0.0.1`, stays inside:

```nginx
location / {
    proxy_bind 127.0.0.2;
    proxy_set_header X-Forwarded-For   $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_pass http://127.0.0.1:8080;
}
```

```yaml
svcmon:
  access:
    allow-outside: true        # only when people outside should reach it, through the gateway's sign-in
    public-proxies: [127.0.0.2]
```

**Check it.** The start-up log has an `Access:` line with the setting and both lists. A signed-in user sees the same in Settings, under Access, together with how the hub sees their browser: inside or outside, its address, and whether it came over HTTPS. `GET /api/v1/access` returns the same. Open the dashboard from a phone on mobile data and confirm that it is seen as outside, and with `allow-outside: false` that it is refused.

## Audit

The hub keeps a record of who signed in and who changed what. Administrators read it in Settings, under Activity, or at `GET /api/v1/audit`; nobody else can.

| Part | Kept | What is in it |
|---|---|---|
| Sign-ins | 30 days (`svcmon.audit.sign-in-days`) | Signing in, with the reason a failure failed (`unknown_user`, `wrong_password`, `account_disabled`, `initial_password_inside_only`); too many attempts; refused for where it came from (`outside_not_allowed`, `insecure_transport`); signing out; a sign-in ended by its owner or an administrator; password changes (and wrong current passwords); resets, by an administrator or with `users reset` |
| Changes | 365 days (`svcmon.audit.change-days`) | Every POST, PUT, PATCH and DELETE a person sends under `/api/`, whether it worked or not (except those that are sign-in events: signing in and out, password changes and resets, ending a sign-in), as its route (`DELETE /api/v1/checks/{id}`), the id or user name it was about and the outcome (`ok` or the hub's error code); a token, enrollment token or join key made or revoked is named, with the first 8 characters of its id (as `svcmon token list` shows it); each agent that registers, with the name of the enrollment token or join key it used |

Each event also has the time, who it was (a user name, an API token's name, a server's name for its agent, `hub` for the hub itself, or `unknown`), the client address and whether that is inside or outside. Maintenance windows (see "Maintenance") are changes too: a person's as API calls, with the server and the length; an agent opening or ending its own server's window as `maintenance_started` and `maintenance_ended`; the hub ending one itself as `maintenance_ended`, with why.

What it never holds:
- A request body, so no check settings, alert addresses or secrets.
- A password, token or cookie.
- A name nobody has: it is written as `unknown`, since it may be a password typed into the wrong box.

Text is cut to one line of at most 200 characters. The agents' own calls (reports, heartbeats, declared checks) are not recorded, apart from registering and maintenance windows, and neither is reading. A refusal that repeats (too many attempts, or a script outside trying again and again) is recorded once per address every 15 minutes.

`GET /api/v1/audit` answers newest first, as `{"events": [...], "next": <id>}`. It takes `category` (`sign_in` or `change`; both when left out), `limit` (1 to 500, 100 by default) and `before`: pass `next` to get the page after. `next` is absent on the last page. Old events are deleted every few hours, each part after its own number of days (1 to 3650).

## Stored secrets

The hub stores the alert channels' secrets (webhook, Slack and Discord addresses, webhook header values, signing secrets, the SMTP password) and HTTP checks' header values encrypted, with AES-256-GCM. The key is made at the first start and kept in `secrets-key.json` in the data folder, readable only by the hub's account on Linux and macOS (on Windows the data folder's permissions protect it), or in the file `svcmon.secrets.key-file` names. Nothing else is encrypted: names, targets and the other settings stay readable in the database.

- **What it protects:** a copy of the database without the key, such as a backup of `svcmon.db` alone or a dump of it, gives none of the secrets away. Someone who can also read the key file can read them, so keep the key out of the database's backups: point `svcmon.secrets.key-file` at a file outside the data folder (a mounted secret, say) and back it up on its own.
- **Keep a copy of the key.** Without it the stored secrets cannot be read. A hub whose key file is missing, or does not open what is stored, refuses to start and names the file; it never makes a new key over secrets it cannot read.
- `java -jar svcmon-hub.jar secrets status` shows where the key file is and how many secrets are encrypted, not yet encrypted (the hub encrypts them at its next start) or unreadable, and where.
- `secrets rotate-key` makes a new key and encrypts every stored secret with it again. The old key stays in the file until nothing uses it, so stopping halfway leaves everything readable. Stopping the hub first is safest.
- `secrets forget-unreadable` is for a key that is lost for good: it removes the secrets no key can read (and makes a new key file when there is none), switches off the alert channels that lost one, and lists what to enter again.

Like `users reset`, these commands read the hub's settings (`application.yml` in the current folder, `--svcmon.*` flags) and need someone who may write the data folder.

## Build the agent and CLI

Needs Go 1.27 or newer (https://go.dev/dl/). One command builds every platform, with no C toolchain:

```bash
cd agent
go build -trimpath -ldflags "-s -w" -o bin/svcmon ./cmd/svcmon
GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o bin/svcmon-linux-amd64 ./cmd/svcmon
```

Binaries are about 7 MB. To keep Go's caches off the system drive set `GOPATH` and `GOCACHE` to another location.

## Monitor a server

Nothing is monitored on a server until someone lists what to watch: an admin in the hub, or the person setting up the server in its `checks.json` (see "Checks declared by the agent").

```bash
# on your machine: log in once, then create a one-time enrollment token
svcmon login --hub http://hub:8080 --token svm_a_...
svcmon agent token --name web01

# on web01 (Administrator / root): enroll, install the service, start it
svcmon agent install --hub http://hub:8080 --token svm_e_... --cluster prod

# see what services exist on web01, then choose
svcmon agent services --filter iis
svcmon check add service W3SVC --server web01
svcmon agent containers --filter web     # Docker or Podman containers, running or not
svcmon check add container web --server web01
svcmon check add cpu --server web01 --warn 85 --crit 95
svcmon check add disk C: --server web01 --warn 80 --crit 90
svcmon check add http https://web01/health --server web01 --run-from agent
svcmon check add ping db01 --name "database host"      # runs on the hub

svcmon status                  # exit code 0 ok, 1 warning, 2 down, 3 unknown or error
svcmon status --cluster prod --watch
```

`svcmon agent run --once --config FILE` runs every assigned check once and prints the results, which is handy for testing. The agent keeps its config (`agent.json`) and, when it runs as a service, its log (`agent.log`) in the same folder as the `svcmon` program itself, so give the program a folder of its own before you install it (for example `F:\services\svcmon-agent` or `/opt/svcmon`); `--config FILE` puts the config somewhere else. The installed service runs the program where it sits, so do not move it afterwards. The config holds the agent's token and is readable only by SYSTEM, Administrators and the installing user (Windows) or the owner (Unix). It buffers up to 5000 results while the hub is unreachable and sends failures within about a second.

**Enrollment tokens are single use and short lived** (60 minutes by default, up to 24 hours: `svcmon agent token --ttl 1440`, or the "Valid for" choice on the dashboard's Add server page). A token lets a machine join the hub, so it should not sit around unused; it is shown once and only its hash is kept, so a lost or used one is replaced by creating another (revoke unused ones on the Tokens page). Once an agent has enrolled it holds its own permanent agent token in `agent.json`, and the enrollment token is no longer needed.

**Join keys register many servers with one command.** Instead of a token per server, create a reusable join key (`svcmon join-key create --name "app servers"`, or Add server in the dashboard) and run the same `svcmon agent install --hub http://hub:8080 --token svm_j_...` on every server; each one registers itself. A join key works until you revoke it (`svcmon join-key revoke <id>`), unless you give it `--expires-days`. With `--cluster prod` every server it registers lands in that cluster, and a server that asks for another cluster is refused. `svcmon join-key list` shows how many servers each key has registered and when it was last used, never the key itself. Anyone holding a join key can add servers, so keep it like a password and revoke it if it leaks; servers it already registered keep their own credentials and are not affected. A name that is already registered is still refused.

**An agent that is already enrolled** (its `agent.json` exists and the server is still on the hub) needs no token: `svcmon agent install` just installs the service from that file. To enroll it again, for example after the server was deleted on the hub or the hub was rebuilt, pass a new enrollment token: `svcmon agent install --token svm_e_...` replaces the old enrollment (`--hub` defaults to the hub in the old file, and the old file is kept if the hub refuses the token). A hub refuses a name that is already registered, so delete the old server entry first (or pass `--name`).

### Checks declared by the agent

Checks are normally made in the hub (the dashboard, `svcmon check add`, the API) and the agent runs what the hub assigns. A server can also declare its own: put a `checks.json` beside `agent.json` and the agent sends it to the hub when it starts and whenever the file has changed (it looks on each config poll, once a minute). The hub creates, updates and switches off checks to match, and the agent runs them from its ordinary list. This suits a file that ships with the server's own deployment, for example next to a compose project.

```json
{
  "checks": [
    { "type": "container", "target": "web", "intervalSeconds": 30, "failuresBeforeDown": 2 },
    { "type": "service", "target": "nginx.service", "name": "Nginx" },
    { "type": "disk", "target": "/", "config": { "warn": 80, "crit": 90 } }
  ]
}
```

- **On by default:** whoever sets up a server knows what it should run, so they list it there instead of installing the agent and then going to the hub. An admin who wants only the hub to list checks sets `svcmon.agent-declared-checks: false`; the hub then refuses a declaration and the agent logs that once. An agent can declare checks only for its own server and only ones that run on the agent (a declared `http` check runs from the agent, never from the hub), up to `svcmon.agent-declared-checks-limit` (200).
- **Settings:** `type` (required), `target`, `name` (made up from the type and target when missing), `config`, `intervalSeconds`, `timeoutMs`, `failuresBeforeDown` and `id`. Unknown settings are errors. A check is told apart by its type and target, or by its `id` when you give one, which you need for two checks of the same type and target. Editing the interval or thresholds keeps the check and its history; a different target is a new check.
- **The agent wins.** A declared check replaces the hub's settings for that check on every sync, and a check made in the hub with the same type and target is taken over, with its history. A check shows where it comes from (`source` is `HUB` or `AGENT` in the API). The hub refuses to edit or delete a declared check, since the next sync would undo it, except its on/off switch, so a noisy one can be muted without touching the server.
- **Taking a check out of the file** switches it off and marks it `removedFromFile`; it is not deleted, so its history stays, and it can be deleted in the hub. It comes back on when the file lists it again. A missing file declares nothing, so deleting the file switches nothing off; an empty list (`{"checks":[]}`) does.
- **Mistakes:** the hub refuses a bad entry and says why, and the others still apply. A broken file is logged by the agent and the hub keeps the last list it was given.
- **Manage it from the server:** `svcmon agent check add <type> [target] [flags]`, `svcmon agent check rm <name|id|type [target]>` and `svcmon agent check list [--json]` edit the file and send it to the hub at once, with the agent's own token, so no CLI or dashboard login is needed. `add` takes the flags of `svcmon check add` (`--name --interval --timeout --failures --warn --crit --keyword --expect-status --ignore-tls --no-redirects --cert-warn-days --socket --set k=v`) plus `--id`, `--config FILE` and `--no-declare` (only change the file). The same type and target twice is refused unless you give `--id`; to change a check, `rm` and `add` it again (it keeps its history). The file is saved even if the hub cannot be reached or has the switch off, and the command then exits with a warning; the running agent sends it later.
- **Start from a template:** `svcmon agent check init` writes `checks.example.json` beside `agent.json` with one example of every kind of check (service, container, CPU, memory, disk, HTTP, TCP, ping). Edit it down to what the server needs and save it as `checks.json`, or skip the file and add checks one at a time with `svcmon agent check add`. The agent never reads the example, so writing it declares nothing. It refuses to replace an existing example unless you add `--force`; `--stdout` prints it, for example `svcmon agent check init --stdout > checks.json`.
- **If the hub is down:** the agent keeps the check list the hub last gave it in `assigned.json` beside `agent.json` (private to the owner, safe to delete). An agent started while the hub does not answer runs that list at once, buffers results and sends them when the hub is back; the next config poll swaps in the hub's list. The file has no HTTP header values (often a token for another system): the agent keeps those in memory only, so a check with headers waits for the hub instead. A hub that answers with a refusal (token revoked, server deleted) is not worked around. Alerts are still sent by the hub, so a hub that is down alerts nobody. A check the hub never saw has no id and is not in the cache.
- `svcmon agent declare [--config FILE]` sends the file now and shows what the hub did with each entry; `--dry-run` only checks the file. `svcmon agent run --once` declares first. A UTF-8 byte order mark from Notepad or PowerShell is fine.

### More commands

```bash
svcmon hub                       # hub identity, version and Java runtime age
svcmon server web01              # one server with its checks
svcmon check list                # also: show, run, rm <check>
svcmon check history <check> --since 2h
svcmon token create --name ci --scope read
svcmon token list                # with who made each; also: token revoke <id>
svcmon join-key create --name "app servers" --cluster prod   # reusable; also: join-key list, join-key revoke <id>
svcmon agent enroll --hub http://hub:8080 --token svm_e_...   # enroll without installing the service
svcmon agent check add cpu --warn 80 --crit 90   # on the server: edit checks.json and send it; also: check rm, check list, check init
svcmon agent declare             # send checks.json to the hub now; --dry-run only checks the file
sudo svcmon agent maintenance 20m && sudo reboot   # hold back this server's alerts while it restarts (see "Maintenance")
svcmon agent uninstall           # stop and remove the OS service
```

`svcmon help` lists every command and flag.

## Upgrading

An upgrade keeps everything that identifies the installation: the hub's database, settings and tokens, and each agent's `agent.json` (its token), `checks.json` and `assigned.json`. Nothing is enrolled again. Do the hub first (it carries the dashboard), then the agents, and check each with `svcmon hub` or `svcmon version` afterwards. The release page has the same steps for the downloaded files.

**From a hub with the local admin account (0.1).** People now sign in as users. The local admin becomes the administrator `admin` with its password, and its old sign-ins end. Settings under `svcmon.local-admin` stop the hub with a message: remove them, or move `username` to `svcmon.users.initial-admin-username` before the upgrade (it names the account the old one turns into) and `session-hours` to `svcmon.sessions.max-hours`. API tokens and agents are unchanged.

**From a hub that used a provider's sign-in or the dashboard's proxy mode.** The hub no longer accepts a provider's tokens, and the dashboard always signs in with the hub's own accounts. Settings under `svcmon.jwt` and `svcmon.ui.proxy` stop the hub with a message, also when they come from environment variables (`SVCMON_JWT_ISSUER` and the like), and so do leftover `SVCMON_LOCALADMIN_*` variables. Remove them. Make the gateway a gate (see "Behind a sign-in gateway"): nginx stops adding the token and gates `/` and `/api/` instead, leaving `/api/v1/agent/` and `/api/v1/health` alone. Remove `"proxy"` from the dashboard's `config.json` if it is served from a folder. People then sign in with a hub account: an administrator who signed in only through the provider needs one (the old local admin became the user `admin`), made from inside with `users reset` or by another administrator.

**To a hub that encrypts stored secrets (0.3.0).** At its first start the hub makes `secrets-key.json` in the data folder and encrypts the alert channel secrets and HTTP check header values already stored; the log says how many. It then rebuilds the database file once (`VACUUM`), so no copy of them as they were is left in its free space or its log; a large database takes a moment. An older hub cannot read them, so going back needs the copy of the data folder taken before the upgrade. Back up the key file from now on (see "Stored secrets").

**To a hub with sign-in with an identity provider.** The database gains the provider's issuer and subject for users and how each sign-in was made (migration V7); there is nothing to do, and sign-in with a provider stays off until `svcmon.oidc.issuer` is set. A hub that people reached through a sign-in gateway can then drop the gateway: see "Sign-in with an identity provider".

**A hub that people reach from outside the internal network.** A hub with internal-only access refuses everyone outside until `svcmon.access.allow-outside: true` is set, and then only over HTTPS. Before upgrading such a hub, check that the proxy in front of it sends `X-Forwarded-For` and `X-Forwarded-Proto` (see "Access from outside the internal network"); a proxy on the same machine that does not send them makes every request look inside. Agents are not affected either way.

**The hub.** Build or unpack the new jar and run the installer again, with `--dry-run` / `-DryRun` first: the plan says "upgrade" and lists what is kept (see [hub/service](../hub/service/README.md); on Windows run `install.ps1` from the new [package](../hub/service/README.md#windows-package-no-download) or pass `-JarPath`). It stops the service, replaces the jar and starts it again; the database is migrated when the hub starts. Copy the data folder first if you want a way back. Without the installer, stop the hub and start it with the new jar. One change to know about: a hub built after the agent-declared checks work accepts them by default, so set `svcmon.agent-declared-checks: false` if only the admin should list checks.

**The dashboard.** It is inside the hub jar, so upgrading the hub upgrades it. If your `application.yml` still has a `ui-dir:` line, the hub serves that older folder instead: remove the line and restart the service. A dashboard hosted elsewhere, or served from a folder on purpose, is upgraded by replacing `index.html` and the `assets/` folder in the folder the hub serves (`svcmon.ui-dir`) with the new build's, keeping your `config.json`. No restart is needed: `index.html` is never cached and the other files carry a hash in their names, so a normal reload shows the new one.

**The agent.** The service runs the program file where `svcmon agent install` put it, so an upgrade replaces that file while the service is stopped. Do not run `agent install` again: on Windows it says the service is already installed. A stop of a few seconds is far below the 90 seconds (`svcmon.agent-stale-seconds`) before the hub shows a server offline. The release has the Windows program as an `.exe` and the others as a tarball, `svcmon-agent-<version>-<os>-<cpu>.tar.gz`, whose folder of the same name holds `svcmon` ready to run; releases up to 0.3.0 had the bare program for every system, so for those copy the downloaded file itself.

```powershell
# Windows, elevated PowerShell (run on the Windows machine used for the first install)
Stop-Service svcmon-agent
Copy-Item .\svcmon-agent-<version>-windows-amd64.exe C:\path\to\the\installed\svcmon.exe -Force
Start-Service svcmon-agent
```

```bash
# Linux, as root: same idea with systemd (run for real: an Ubuntu 26.04 server's agent, 0.2.3 to 0.3.0)
tar -xzf svcmon-agent-<version>-linux-amd64.tar.gz
systemctl stop svcmon-agent
cp svcmon-agent-<version>-linux-amd64/svcmon /path/to/the/installed/svcmon
systemctl start svcmon-agent

# macOS (not tried on a real system), as root
tar -xzf svcmon-agent-<version>-darwin-arm64.tar.gz
launchctl unload /Library/LaunchDaemons/io.primelogiclab.svcmon.agent.plist
cp svcmon-agent-<version>-darwin-arm64/svcmon /path/to/the/installed/svcmon
launchctl load -w /Library/LaunchDaemons/io.primelogiclab.svcmon.agent.plist
```

The service is shown as "Service Monitor agent" (the hub's is "Service Monitor hub"). An agent installed by an earlier build is listed as "svcmon monitoring agent" and keeps that name through an upgrade; on Windows rename it from an elevated prompt with `sc.exe config svcmon-agent DisplayName= "Service Monitor agent"`.

The Windows steps have been run for real (hub and agent upgraded in place on the development machine), and so have the Linux agent's (an agent installed with `svcmon agent install` on an Ubuntu 26.04 server, upgraded from 0.2.3 to 0.3.0 with the hub already on 0.3.0, from the bare program file; it reported again within seconds); the macOS commands follow from how the installer registers the service.

## Alerts

An alert channel is a place the hub sends a message when something changes status. There are four types: **webhook** (JSON, optionally signed), **Slack**, **Discord** and **email** (SMTP). Administrators manage channels in the dashboard under Settings, Alerts (add, edit, send a test, disable, delete, and see whether each one still delivers), through the API or with the CLI. Each says which new statuses it wants; the default is DOWN, WARN and UP, so you also hear about recoveries.

```bash
svcmon alert add slack --name ops --url https://hooks.slack.com/services/T000/B000/XXXX
svcmon alert add discord --name chat --url https://discord.com/api/webhooks/1/xxxx --on down,up
svcmon alert add webhook --name pager --url https://alerts.internal/hook --header "Authorization: Bearer abc" --signing-secret s3cret
svcmon alert add email --name mail --smtp-host smtp.example.com --smtp-user svcmon --from svcmon@example.com --to ops@example.com --to oncall@example.com
svcmon alert add email --name sms --smtp-host smtp.example.com --from svcmon@example.com --to 5551234@sms.example.com --format text   # plain text only
svcmon alert test ops            # sends one test message and says whether it arrived
svcmon alert list                # state, last success and last error for every channel
svcmon alert set ops --on down   # changes only what you give; stored secrets are kept
svcmon alert set pager --remove-signing-secret            # stop signing webhook bodies
svcmon alert set mail --smtp-user= --remove-smtp-password # stop signing in to the mail server
svcmon alert disable ops         # also: enable, rm, show
```

What triggers a message:
- A check changing status, after its "failures before down" count is reached.
- An agent going silent for longer than `svcmon.agent-stale-seconds`, or reporting again. When an agent dies its checks stop reporting and never change status, so without this the most common failure would raise no alert.

A failing delivery is retried (after 0, 2 and 5 seconds by default) when the problem looks temporary, and then the error is kept and shown by `svcmon alert list` and on the dashboard's Alerts page. It says where and why, for example "Could not connect to hooks.example.com:443: the connection was refused" or "Could not find the mail server smtp.example.com". Deliveries run in the background, so a slow receiver never delays checks or other channels.

Safety:
- Webhook URLs, header values, signing secrets and the SMTP password are secrets. The API, CLI and dashboard show them masked, error messages never repeat a URL (they name only its host and port, as the masked URL does), and an update that sends a masked value back keeps the stored one (in the dashboard, leave the field empty). To remove a signing secret or the SMTP password, send it as `null` (`--remove-signing-secret` or `--remove-smtp-password` on `svcmon alert set`, Remove in the dashboard); leaving it out or empty keeps it. They are stored in the hub's database encrypted with the hub's key (see "Stored secrets"), and the key sits in the data folder by default, so protect that folder. On the command line prefer the environment variables `SVCMON_ALERT_URL`, `SVCMON_SMTP_PASSWORD` and `SVCMON_ALERT_SIGNING_SECRET`, which stay out of shell history and process lists.
- Slack and Discord URLs must be https. Email defaults to STARTTLS and refuses to fall back to clear text; `--security none` is for a trusted internal relay.
- An email carries a plain-text part and an HTML part, so every client shows something readable: a coloured status band with the status written out, what happened, the check's message, a details table and, when `svcmon.public-url` is set, an "Open in dashboard" button to the server's page. The HTML has no images, scripts, web fonts or tracking; every name, target and message an agent supplies is escaped, and text-direction tricks are removed. A channel's `format` (`--format`) is `html` by default; `text` sends the plain text alone, for pagers and email-to-SMS gateways. Channels made before this setting existed get HTML.
- With a signing secret, webhook bodies are signed: the hub sends `X-Svcmon-Signature: sha256=<HMAC-SHA256 of the body>`. The JSON has `event`, `kind` (`check`, `server` or `test`), `hub`, `time`, `subject`, `from`, `to` and `message`.
- Names and messages can come from agents, so Slack markup is escaped, Discord mentions are switched off, and mail headers cannot be injected.

## Maintenance

Before a planned restart, open a maintenance window for the server: while it is open the hub sends no alert about that server, neither about its agent going quiet nor about any check linked to it (its agent's checks, and hub checks given that server). Other servers keep alerting, and the dashboard still shows the truth: the server goes red while it restarts, with a Maintenance tag and the time the window ends.

```bash
svcmon maintenance start web01 30m --reason "kernel update"   # an admin, from anywhere
sudo svcmon agent maintenance 20m && sudo reboot              # on the server, with the agent's own credential
svcmon maintenance list                                       # servers in maintenance, until when, by whom
svcmon maintenance end web01                                  # also: svcmon agent maintenance end
```

How a window ends:
- **Early, once everything is back** (the default). Once something went down while it was open (the agent quiet for longer than two heartbeats, or a check no longer UP), it ends as soon as the agent reports again and every enabled check of the server has run since and is UP, or as it was before for a check that was already down. A window that nothing disturbed runs to its time. With `--full` (in the dashboard, untick "End early once everything is back") it stays open for the whole time, for work with several restarts.
- **At its time limit**, or **by hand** (`svcmon maintenance end`, End now in the dashboard).
- Whatever is then not as it was when the window opened alerts **once**, with a message that starts "After maintenance:", so a server that never comes back from its restart still raises an alert. A check that runs rarely holds an early end until it has run again.
- Opening a window that is already open moves its end later, never sooner, and replaces its reason and way of ending; who opened it and how things stood then are kept.

An admin opens a window for 1 minute to 24 hours. A server's agent may open one for its own server only, for at most `svcmon.maintenance.agent-max-minutes` (60), and only while `svcmon.maintenance.agent-allowed` is true (the default; false leaves windows to admins); it may always end its own server's window, since that only lets alerts out again. The reason is optional, one line of at most 200 characters, shown on the dashboard and by `svcmon maintenance list`; it is never sent in alerts or written to the audit. The audit records each window opened and ended: a person's as API calls, an agent's as `maintenance_started` and `maintenance_ended`, and the hub's own ending as `maintenance_ended` by `hub`, with why (`everything is back` or `time limit`). Windows are kept in the database, so a hub restart does not end them; deleting a server deletes its window.

A check on another server, or a hub check with no server, that probes this server (its website, say) is not held back; give such a check the server (`--server web01`) to have it held back with the rest.

## API (all under `/api/v1`, JSON, `Authorization: Bearer <token>` or a signed-in user's cookie)

A user's role counts as the scope of the same name. Errors are `{"error": "<code>", "message": "..."}`.

| Method and path | Scope | Purpose |
|---|---|---|
| `GET /health` | none | Liveness probe |
| `GET /hub` | read | Hub ID, version, Java runtime age and warning |
| `GET /session`, `POST /session`, `DELETE /session` | none | Who is signed in (`user.provider` is true for the identity provider's users) and, only then, how the hub sees the browser (`network` inside or outside, `address`); for anyone, what the sign-in page shows (`passwordSignIn`, false where only the provider's sign-in works, and `provider` with its `label` and `startUrl` on a hub with one), never whether a sign-in from there would be refused; sign in with a user name and password (sets the cookie; wrong attempts are throttled); sign out, which answers `{"providerSignOut": "<address>"}` for a sign-in made with the provider when it has an end-session endpoint, and 204 otherwise |
| `GET /oidc/start`, `GET /oidc/callback` | none | Where the browser goes to sign in with the identity provider and comes back; both answer with redirects, and with `?signin_error=<code>` on the dashboard when it did not work |
| `GET /oidc/jwks` | none | The hub's public key, for the identity provider (404 without one) |
| `GET /oidc` | admin | How sign-in with the identity provider is set up; nothing secret |
| `GET /access` | read | Where people may use the hub from (`allowOutside`, `internalNetworks`, `publicProxies`) and how it sees the caller (`network`, `address`, `secure`) |
| `GET /audit?category=&before=&limit=` | admin | The audit, newest first: `{events, next}`; see "Audit" |
| `POST /session/live-ticket` | a user | A one-time ticket for the live view, valid 30 seconds |
| `PUT /me/password` | a user | Change your own password: `{"currentPassword", "newPassword"}` |
| `GET /sessions`, `DELETE /sessions/{id}` | a user | Your sign-ins (an administrator sees and ends everyone's) |
| `GET/POST /users`, `PATCH/DELETE /users/{id}`, `POST /users/{id}/password-reset` | admin | Users; new and reset passwords appear once in the answer |
| `GET /me` | read | Who is calling: `method` (`session` or `token`), `name` and `scope`; lets a dashboard that holds no token show who is signed in |
| `GET /status` | read | Roll-up: summary, clusters, servers, checks |
| `GET /live` (WebSocket) | read, sent in the first frame | Pushes the same roll-up whenever it changes, for the dashboard's Live switch; see below |
| `GET /servers/{id}/status` | read | One server with its checks |
| `GET/POST /checks`, `GET/PUT/DELETE /checks/{id}` | read / admin | Manage checks. HTTP header values (`config.headers`) are shown masked (`********`); an update that sends a masked value back keeps the stored one, and a masked header the check has no value for is refused. The agent that runs the check gets the real values. An HTTP target with a user name or password is refused (400) |
| `POST /checks/{id}/run` | admin | Run a hub-side check now |
| `GET /checks/{id}/results?since=&limit=` | read | History, newest first |
| `GET /servers`, `GET /servers/{id}`, `PATCH /servers/{id}`, `DELETE /servers/{id}` | read / admin | Servers and clusters |
| `POST /servers/{id}/maintenance`, `DELETE /servers/{id}/maintenance` | admin | Open or extend a maintenance window, `{"minutes": 1-1440, "reason": "...", "untilBack": true}`, answered with the window; end it now, 404 `no_maintenance` when none is open (see "Maintenance"). `GET /status` shows an open window as the server's `maintenance`: `startedAt`, `endsAt`, `reason`, `startedBy`, `startedByKind`, `untilBack` |
| `GET/POST /tokens`, `DELETE /tokens/{id}` | admin | API tokens (ADMIN or READ). The list has every token, each with who made it: `createdBy` (a name) and `createdByKind` (`user`, `token`, `join_key` or `enrollment_token` for an agent's credential, `hub` for one made at start-up); both absent for tokens made before the hub recorded it. `ownerId` is the user it acts for (absent: nobody), and `limit` is `suspended` or `read_only` while that user's account limits it |
| `POST /enrollment-tokens` | admin | One-time token to register an agent |
| `GET/POST /join-keys`, `DELETE /join-keys/{id}` | admin | Reusable join keys: register any number of agents until revoked or expired; optional cluster; who made each, as for `/tokens` |
| `GET/POST /alert-channels`, `GET/PUT/DELETE /alert-channels/{id}` | admin | Alert channels; secrets are always masked. A PUT changes only what it carries: `name`, `enabled`, `statuses` or `config` left out keeps its stored value, so `{"enabled": false}` switches a channel off and keeps every setting. A `config` that is sent replaces the stored one as a whole: a setting left out of it is dropped (a webhook header, for example), goes back to its default or, when it is required, is refused. Within it a secret left out, empty or sent back masked keeps its stored value, and one sent as `null` is removed (the URL cannot be) |
| `POST /alert-channels/{id}/test` | admin | Send one test alert now |
| `POST /agent/register`, `GET /agent/config`, `POST /agent/report`, `PUT /agent/checks`, `POST/DELETE /agent/maintenance` | enroll or join key / agent | Agent protocol (agents only call out). `PUT /agent/checks` declares the agent's own checks and is refused when `svcmon.agent-declared-checks` is set to false. `POST /agent/maintenance` opens or extends a maintenance window for the agent's own server (body as for `/servers/{id}/maintenance`, at most `svcmon.maintenance.agent-max-minutes`), refused with 403 `agent_maintenance_off` when `svcmon.maintenance.agent-allowed` is false; `DELETE` ends it |

### Live view (WebSocket)

Polling `GET /status` is how every client works by default. For a dashboard someone is watching, `GET /api/v1/live` upgrades to a WebSocket that pushes the roll-up as it changes, so there is no refresh delay and no repeated requests. The web UI has a **Live** switch for it and turns it off again after 5 minutes without activity.

A browser cannot set an `Authorization` header on a WebSocket, and a token in the address would end up in access logs, so the first frame carries the credential, within 5 seconds: a signed-in user's page sends `{"type":"auth","ticket":"..."}` with a ticket from `POST /session/live-ticket` (one use, 30 seconds; the connection closes when that sign-in ends), and a client with a READ or ADMIN token sends `{"type":"auth","token":"..."}`. The hub then sends `{"type":"status","data":{...}}` (the body of `GET /status`) at once and again after each change, checked once a second; a client that sends `{"type":"ping"}` gets `{"type":"pong"}` (the dashboard does so every 25 seconds, which keeps the link open through load balancers that drop quiet connections). A wrong or unsuitable token, an invalid frame, a revoked or expired token and 90 seconds of silence close the connection; the token is never echoed or logged. The socket never reads cookies, so any origin may open it and the CORS list does not apply to it. `svcmon.live-max-sessions` caps how many may be open (more are refused with close code 1013).

Behind a load balancer it must pass WebSocket upgrades (`Upgrade` and `Connection` headers) to the hub and allow idle connections for at least 30 seconds. If it does not, the Live switch tells the user it is unavailable and the dashboard keeps polling.

Check types: `HTTP`, `TCP`, `PING` run on the hub or on an agent; `SERVICE`, `CONTAINER`, `CPU`, `MEMORY`, `DISK` run on an agent and need a server.

**HTTP checks** show that the system behind a URL answers: UP when the status code is accepted (`expectStatus`, 200-299 unless set) and the body contains `keyword`, if set. They do not sign in. A URL with a user name or password (`https://user:pw@host/`) is refused, by the API and by `svcmon agent check add`, because a check's address is shown to anyone who can read checks and printed in alerts. For a page behind a login, accept its answer instead: `--expect-status 200-299,401` (config `expectStatus`). Logins stored before this version are removed from the URL, and from a name made from it, when the hub is upgraded.

**Container checks** (`CONTAINER`, target = the container's name) ask Docker or Podman about one container through its local socket. The agent does this on the server, so the hub still opens no connection to it, and it only sends read requests (list and inspect): it cannot start, stop or change a container. A running container is UP, and when it has a health check it must report healthy; a health check that is still starting or a container in a restart loop is WARN; unhealthy, paused, exited, dead, created or missing is DOWN. A runtime that cannot be reached (no socket, no permission) is UNKNOWN, not DOWN. The message shows the image, uptime and restart count, never the container's environment. The agent finds the socket itself (`DOCKER_HOST` when it is a `unix://` address, `/var/run/docker.sock`, Podman's system and per-user sockets, Docker Desktop's on macOS, and on Windows the named pipes of Docker Desktop and the Podman machine); `--socket PATH` on `check add` (config key `socket`, the only key the hub accepts for this type) names one, and a Windows pipe is written `\\.\pipe\docker_engine` (or `npipe:////./pipe/docker_engine`). Reading the socket needs root or membership of the runtime's group, which an agent running as root has, and the socket is as powerful as root, which is why the agent never writes to it. Nothing is discovered automatically: `svcmon agent containers` only lists. If the account the agent runs as is refused by a Windows pipe's access rules, the check is UNKNOWN with a note saying so.

## Configuration (`hub/src/main/resources/application.yml`, or `--svcmon.*` flags)

| Key | Default | Meaning |
|---|---|---|
| `server.port` | 8080 | HTTP port |
| `svcmon.data-dir` | `./data` | Where the SQLite database lives |
| `svcmon.secrets.key-file` | unset | The key file the stored secrets are encrypted with; unset means `secrets-key.json` in the data folder. See "Stored secrets" |
| `svcmon.retention-days` | 30 | Raw results older than this are deleted |
| `svcmon.agent-heartbeat-seconds` | 30 | How often agents are told to report |
| `svcmon.agent-stale-seconds` | 90 | Silence after which a server shows as offline |
| `svcmon.ui-enabled` | true | Serve the dashboard (from `ui-dir`, else from inside the jar if it has one). false makes the hub headless |
| `svcmon.ui-dir` | unset | Folder with the built web UI, served at `/` instead of the one inside the jar. A missing folder only logs a warning and serves none |
| `svcmon.embedded-ui` | `classpath:/ui/` | Where inside the jar the dashboard sits. Only tests change it |
| `svcmon.cors-allowed-origins` | empty | Exact origins allowed to call the API from a browser; empty turns CORS off |
| `svcmon.live-max-sessions` | 50 | Most dashboards that may hold the live WebSocket open at once; more are refused (close code 1013) and keep polling |
| `svcmon.public-url` | unset | The address people open the dashboard at (`https://monitor.example.com`, a path is fine, no query or fragment). Alert emails then get an "Open in dashboard" button; unset means no button. A wrong value stops the start-up |
| `svcmon.agent-declared-checks` | true | Lets agents declare their own checks from a `checks.json` beside their config (see "Checks declared by the agent"). Set to false and the hub refuses declarations, so only the admin lists what is monitored |
| `svcmon.agent-declared-checks-limit` | 200 | Most checks one server may declare (1 to 1000); more is refused. A value outside the range stops the start-up |
| `svcmon.maintenance.agent-allowed` | true | Lets a server's agent open a maintenance window for its own server (`svcmon agent maintenance`, see "Maintenance"); false leaves windows to admins |
| `svcmon.maintenance.agent-max-minutes` | 60 | Longest maintenance window an agent may open (1 to 1440; an admin may open one of up to 1440). A value outside the range stops the start-up |
| `svcmon.users.enabled` | true | Sign-in with a user name and password; see "Users and sign-in" |
| `svcmon.users.initial-admin-username` | `admin` | Name of the first administrator, created on a hub without users |
| `svcmon.users.initial-admin-password` | `admin` | Its password, which works only from the internal network and must be changed at the first sign-in |
| `svcmon.sessions.idle-minutes` | 60 | A sign-in not used this long ends, 5 to 1440; the dashboard's own refreshing does not count |
| `svcmon.sessions.max-hours` | 12 | A sign-in ends this long after it began, 1 to 168 |
| `svcmon.access.allow-outside` | false | Lets people outside the internal network sign in, over HTTPS only, and only with the identity provider when the hub has one; API tokens and the initial password still work from inside only. See "Access from outside the internal network" |
| `svcmon.access.internal-networks` | loopback and the private ranges | The internal network, as IP addresses or ranges (`10.0.0.0/8`); setting it replaces the whole list. A name or a `/0` range stops the start-up |
| `svcmon.access.public-proxies` | empty | Proxies that people outside come through; a request that shows up as one of them is outside |
| `svcmon.oidc.issuer` | unset | The identity provider's issuer, exactly as its ID tokens say it (https; plain http only on the same machine). Unset turns sign-in with a provider off. See "Sign-in with an identity provider" |
| `svcmon.oidc.client-id` | unset | The hub's client id at the provider; required with `issuer` |
| `svcmon.oidc.client-auth` | `private-key-jwt` | How the hub proves who it is: with its own key pair, or `client-secret` for a provider that takes nothing else |
| `svcmon.oidc.client-secret-file` | unset | With `client-secret` only: the path of a file that holds the secret |
| `svcmon.oidc.private-key-file` | unset | A key pair of your own instead of the hub's: its private key, PKCS#8 PEM without a password (signing-keys-tool's `-private.pem`); needs `certificate-file` |
| `svcmon.oidc.certificate-file` | unset | That key's certificate (`-cert.pem`), which providers such as Entra ID take uploaded; its expiry is reported and warned about |
| `svcmon.oidc.signing-algorithm` | `RS256` | How the hub signs its proof with its RSA key: `RS256` or `PS256` |
| `svcmon.oidc.scopes` | `openid, profile, email` | Scopes asked for; `openid` is required |
| `svcmon.oidc.roles-claim` | `roles` | Where the ID token lists the person's roles, as a dotted path (`realm_access.roles` for Keycloak) |
| `svcmon.oidc.admin-role` | unset | The provider role that makes someone a hub administrator; required with `issuer` |
| `svcmon.oidc.read-role` | unset | The provider role that makes someone a read-only user; unset means administrators only |
| `svcmon.oidc.username-claim` | `preferred_username` | The ID token claim that names the hub user; `email` is tried when it is missing or does not fit a hub name |
| `svcmon.oidc.button-label` | `Sign in with single sign-on` | The sign-in button's text, at most 60 characters |
| `server.tomcat.remoteip.internal-proxies` | private and loopback addresses | The proxies whose `X-Forwarded-For` and `X-Forwarded-Proto` the hub believes, as a regular expression; narrow it to your load balancers |
| `svcmon.audit.sign-in-days` | 30 | Days the audit keeps sign-in events, 1 to 3650 |
| `svcmon.audit.change-days` | 365 | Days the audit keeps change events, 1 to 3650 |
| `svcmon.alert-retry-delays-ms` | `0,2000,5000` | Waits between delivery attempts for a failing alert channel, in milliseconds |
| `svcmon.allow-insecure-alert-urls` | false | Lets Slack and Discord URLs use http; for tests and local receivers only |
| `svcmon.bootstrap-admin-token` | unset | Use this value (32+ characters) as the first admin token on a fresh database instead of generating one; ignored once an admin token exists |
| `svcmon.new-admin-token` | false | Print an additional new admin token at startup (token recovery) |
