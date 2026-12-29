# Changelog

## Unreleased

- **authentik 2026.11.0 → 2026.11.1** (by index digest `14657b22…`), a patch release: fixes, newer Go, Python and
  Debian packages, no security advisory. No database migrations; the only API change is three response fields that may
  now be `null` (the group of a user expiration rule, and two of user offboarding).
  - **Testing:** upgraded a local instance from 2026.11.0 on the same database (Postgres 18, the Epistola blueprints).
    Every blueprint applies; login, a refused wrong password, password change, recovery and sign-up behave the same
    before and after.

- **NetBird 0.85.2, and a daemon that starts on it.** NetBird 0.84 refuses flags on commands they do not belong to
  and removed `--admin-url`. The daemon was started with `--admin-url`, `--hostname` and `--management-url`, so with
  0.84 or later it crash-looped and the host dropped off the mesh. The daemon now gets only its own flags and
  `netbird up` the rest, which works on 0.82 as well. `portablevps.network.netbird.adminUrl` is gone.
  - **Take this before any `nixpkgs-netbird` with NetBird 0.84 or later.** An Epistola host that updates itself every
    night did not, and was reachable through break-glass SSH only.

- **Alerts on failed and crash-looping systemd services.** Every host's collector now reads the state of its
  service units over D-Bus (the contrib collector's `systemd` receiver, `metrics/systemd` pipeline). A filter keeps
  only the `failed` state, so each unit costs one series instead of eight, and the per-unit CPU time is off.
  - **`SystemdUnitFailed`** (`rules/systemd-units.yml`, warning): a service spent more than half of the last 30
    minutes failed. Catches a oneshot that stays down and a timer job failing on every run.
  - **`SystemdUnitRestartLoop`** (`rules-vlogs/systemd-units.yml`, warning): three or more `Failed with result`
    lines for the same unit within an hour. Catches a `Restart=` service in a crash loop, which is never failed for
    long.
  - podman's healthcheck units are left out of both. Runbook: "Systemd Unit Failed Or Restarting".
  - **Why:** an Epistola `forgejo-upstream-sync` failed every five minutes for seven weeks (a tag moved upstream)
    and nothing alerted. The journal was in VictoriaLogs all along, but the only generic log rule,
    `ApplicationErrorLogs`, matches words like `ERROR` and `Exception`, and no rule looked at units.
  - **Testing:** `apps/monitoring/tests/systemd-units.test.yml` (`vmalert-tool unittest`: a timer job that starts
    failing, a single failed run, a healthcheck unit, a oneshot that fails and is fixed); both rule folders pass
    `vmalert -dryRun`. The receiver and filter ran for 25 seconds on an idle Epistola host and reported ~90 service
    units, as an unprivileged user. `otelcol-contrib validate` accepts a real host's generated configuration and
    rejects an unknown receiver key. The log query, run against the Epistola VictoriaLogs, finds the sync (11
    failures an hour) and nothing in the last hour. Replayed over the week up to 2026-12-19 it would have fired for
    the sync (all week), `epistola-hq`'s Metaspace crash loop (3 hours), dhcpcd crash-looping on four runners and
    `forgejo-runner` stopped during deploys (1–2 hours each). The metric name `systemd_unit_state_ratio` follows
    from VictoriaMetrics' naming of other unit-"1" sums (`postgresql_backends_ratio`); check it after rollout.

- **dhcpcd leaves the mesh and container interfaces alone** (`networking.dhcpcd.denyInterfaces`: the mesh
  interface, `veth*`, `br-*`, `docker*`, `podman*`, `cni*`). When dhcpcd (re)started while the VPN was up, it adopted
  the VPN's address on `wt0` as a "static address" with the mesh route, and its next clean stop deleted both. The VPN
  did not restore them, so the host dropped off the mesh while its public network kept working, and only a reboot
  recovered it. A switch that restarts dhcpcd is such a stop: on 2026-12-16 it cut off three Forgejo runners in a
  row. The runners were primed because Docker's veth churn made dhcpcd 10.3.2 segfault dozens of times a week, each
  restart re-adopting the address. The first dhcpcd stop after a boot is harmless (dhcpcd starts before the VPN).
  - **Rolling this out springs the trap once** on every host whose dhcpcd restarted since its last boot (any host
    switched since then, and the runners), because it restarts dhcpcd with the old state. Reboot such a host before
    switching to this change, or have it restart its VPN right after the switch (`systemctl restart netbird`
    restores the address and route); a host rebooted onto the change is safe from then on.
  - **Testing:** the mechanism read from the runners' persisted journals (`wt0: using static address` after a
    crash restart, `wt0: deleting route to 100.85.0.0/16` at the switch); `nix flake check` passes; on the Epistola
    hosts the generated deny list holds `wt0` plus the container patterns and none of the uplinks (`enp1s0`, `ens3`).

- **Security updates (2026-12-16).**
  - **Traefik 3.7.20 → 3.7.22** (upstream static binary, pinned by its `checksums.txt` hashes; nixos-26.05
    still ships 3.7.16). 3.7.21 fixes four high advisories: GHSA-h422-c34x-hh7w (TLS options shared by pointer
    across routers, so another provider's same-named option could replace an mTLS option), GHSA-m3gr-xf9r-m4pm
    (an unreadable CA file silently disabled client-certificate checks), GHSA-mr26-95m4-7g93 (WASM plugin
    mounts followed symbolic links) and GHSA-wggr-xpvg-397w (Kubernetes cross-provider references). This
    module uses none of those features. 3.7.22 logs a warning for every TLS option that still allows
    non-post-quantum key exchanges, the default one included, on every configuration update: expected noise.
  - **Forgejo 17.0.2 → 17.0.3**, now pinned by index digest (`7bf5cf75…`): security release (issue search
    leaking issues of public repositories with private owners, pull-request heads kept syncing after the
    author lost access, release-attachment deletion across repositories, repository-scoped tokens reading
    other private repositories' metadata, non-admins renaming protected branches, `dump-repo` path
    traversal). Breaking only for setups this module does not use: `REVERSE_PROXY_TRUSTED_PROXIES` now
    applies to reverse-proxy authentication, and `ssh-dss` keys are no longer accepted.
  - **nixos-26.05 → 2026-12-15**: kernel 6.18.68 (needs a reboot), podman 5.8.11, dhcpcd security patches.
    The nixos-unstable sets (postgres, netbird) stay on 2026-11-17.
  - **Testing:** all 15 Epistola hosts evaluate with this branch (`--override-input portablevps`); the
    Traefik archive's hash checked against `checksums.txt` and by `nix-prefetch-url`, and the binary runs
    (`traefik version` 3.7.22); a local Forgejo created on 17.0.2 (SQLite, a user and a repository) starts
    on 17.0.3 with its data intact and no errors in the log.

- **`portablevps.postgres.extraDatabaseLocales`: create an extra database with
  its own collation.** `extraDatabaseLocales.synapse = "C"` creates `synapse`
  from `template0` with UTF8 encoding and `LC_COLLATE`/`LC_CTYPE` `C`, which
  Synapse requires (it refuses the image's `en_US.utf8`). Other databases keep
  the cluster default. Like `extraDatabases`, it only applies to an empty data
  directory; an assertion catches names that are not in `extraDatabases`.

- **authentik 2026.8.7 → 2026.11.0** (by index digest `2621c13c…`), a new release line.
  - **Upgrade notes that matter here:** a Base URL is now required (set through `baseUrl`; a new
    install without it does not start, so the module now warns when it is unset); passwords move onto
    password devices during the migration (`user.set_password()` raises in expressions, reading
    `user.password` still works); `GET /core/applications/` no longer takes `for_user` or evaluates
    policies (use `/core/applications/@accessible/`); the `attributes` filter on the users and groups
    lists is gone and is ignored (unfiltered results); the stock read-only role gains the admin
    interface; refresh-token reuse now revokes the whole token family (30 s grace for concurrent
    refreshes); multi-tenancy is removed. The migration rebuilds the event indexes, blocking writes to
    the events table (upstream: ~12 s per 1M events).
  - **`HealthStartPeriod` 120s → 600s.** Until the worker's migrations finish, `ak healthcheck` fails in
    both containers. The old window plus three retries killed them after ~210 s, which a long migration
    could exceed, and a kill only starts the migration over. The period ends at the first passing check.
  - **Testing:** upgraded a local instance from 2026.8.7 (Postgres 18, the Epistola blueprints, a
    password user) to 2026.11.0. Migrations ran clean (~50 s), every custom blueprint re-applied, login,
    password change, recovery and sign-up worked end to end, and the log lines the authentik alert rules
    match (`send_mail` "Task finished", "Created Event") are unchanged.

- **Security updates (2026-11-27).**
  - **Traefik 3.7.19 → 3.7.20** (upstream static binary, pinned by its `checksums.txt` hashes): fixes
    GHSA-3rh5-223h-cpwr (high: unauthenticated memory exhaustion through the Compress middleware's Brotli
    writer, the Brotli counterpart of GHSA-x5pf-cqh3-2gv8), GHSA-42x2-976f-ph52 (provider credentials in debug
    logs, support dumps and usage statistics) and GHSA-9657-c2gv-wjpj (trailing-dot hosts evade TLS-option
    conflict detection).
  - **authentik 2026.8.5 → 2026.8.7** (by index digest `1675a017…`): security backports for notification
    webhook responses, the forward-auth allowlist, kubeconfig validation, nginx forward-auth path
    normalisation, JWT federation user matching and the SAML inflate size limit. Patch releases on the same
    line, no migrations to act on.
  - **Grafana 13.3.1 → 13.3.2** (CVE-2026-107561, CVE-2026-88960).
  - **nixos-26.05 → 2026-11-24**: kernel 6.18.65 (needs a reboot), libxml2_13 CVE-2026-76781, OpenJDK
    security updates. The nixos-unstable sets (postgres, netbird) stay on 2026-11-17.

- **Security updates (2026-11-19).**
  - **PostgreSQL server 18.6 → 18.7** (default `postgres.image`, pinned by digest). 18.7 is the
    2026-11-12 security release, with dozens of CVEs, most of them code execution by an authenticated
    SQL user (e.g. CVE-2026-120142, CVE-2026-6460). The server runs from this image; the 2026-11-13
    nixpkgs-postgres bump only moved the client and backup tools, so servers stayed on 18.6. A minor
    upgrade on the same data directory; the changed pin restarts the container on switch.
  - **Forgejo 17.0.1 → 17.0.2**: security release (SSH public-key lookup by inexact match, an
    unverified email could be made primary, missing authorization on `/tree-list`, `/find`,
    `/activities/feeds` and `/heatmap`, positional commit-header parsing).
  - **Grafana 13.3.0 → 13.3.1** (6 CVEs), **VictoriaLogs 1.53.0 → 1.54.0** (web-UI XSS, hidden
    fields overridable through the request body, Go 1.27.4), **VictoriaMetrics and vmalert
    1.155.0 → 1.156.0**. Alertmanager stays on 0.34.2: 0.35 has breaking flag changes and no security fixes.
  - **nixos-26.05 → 2026-11-17**: OpenSSH 10.6p2, kernel 6.18.63 (needs a reboot), expat 2.10.0,
    Go 1.27.4, Node.js point releases. **nixos-unstable → 2026-11-17** (postgres and netbird sets).
  - **Testing:** all 15 Epistola hosts evaluate with this branch (`--override-input portablevps`);
    the new postgres image scanned with trivy: no fixable HIGH/CRITICAL left in PostgreSQL or Debian
    beyond one zlib1g rebuild pending, only the Go stdlib of upstream's `gosu`, which drops privileges at
    start and uses no TLS.

- **Feature: `pvps key import`/`export` escrow the admin SSH key too.**
  - **What:** `key import` now also stores the server's admin SSH private key
    (`.local/ssh/servers/<server>_ed25519`) in `op://<vault>/<server>` as the `private key` field, the
    field the keystore already reads in headless mode. It writes through the same stdin template as the
    age key, so the key never appears in argv. It checks that the local pair matches before writing, and
    afterwards that the key read back from 1Password derives the committed public key
    (`keys/servers/<server>-admin.pub`), without connecting to the server. `key export` restores it to a
    fresh laptop, with the same check. A server without a per-server admin key keeps escrowing only its
    age key.
  - **Why:** the keystore could read an escrowed admin key, but nothing could write one, so every admin
    key existed only on the operator's laptop. Losing the laptop meant losing admin SSH to the fleet.
  - **Testing:** unit tests for the field contract, the public-key comparison and the read-back check (a
    faked `ssh-keygen`, plus a real ed25519 pair when `ssh-keygen` is on PATH). Against a live fleet of 15
    servers: every key escrowed and verified, and a `pvps ssh --non-interactive` from a checkout with no
    `.local` at all logged in with the 1Password copy alone.

- **Fix: `server install`/`adopt --password` no longer sends an unresolved reference as the password.**
  - **What:** `--password` is resolved before any connection. An `op://`, `env://` or manager reference that
    fails to resolve, or resolves to an empty value, stops the run with exit 66 and says no login was attempted.
  - **Why:** the resolver fell back to the literal on failure, so when `op read` failed (an expired session, an
    approval prompt nobody saw in a background run) sshpass sent the text `op://...` as the root password. The
    target rejected a correct password, which cost a failed adopt and a misdiagnosis, plus login failures counted
    against the target.
  - **Testing:** unit tests for literal, resolved, failed, empty and unset references; end to end, an adopt with a
    reference to a missing 1Password item against a TEST-NET address stopped with exit 66 before connecting.

- **Security: Traefik 3.7.19, kernel 6.18.62, PostgreSQL 18.7.**
  - **Traefik:** nixos-26.05 ships 3.7.16. Traefik 3.7.18 (2026-11-12) fixes four high advisories. The one that
    matters here is GHSA-cp28-5662-543f: `sanitizePath` did not resolve path-parameter dot-segments (`/api/..;x/`),
    so a backend that resolves them could be reached past a `deniedPathPrefixes` deny. The proxy module now uses
    upstream's static release binary for 3.7.19, pinned by the hashes in its published checksums, so no host
    compiles Traefik. It falls back to `pkgs.traefik` by itself once nixpkgs ships ≥ 3.7.19. Override with
    `services.traefik.package`.
  - **nixpkgs (nixos-26.05 → 2026-11-08):** kernel 6.18.60 → 6.18.62. It takes effect after a reboot.
  - **nixpkgs-postgres / nixpkgs-netbird (nixos-unstable → 2026-11-11):** PostgreSQL 18.6 → 18.7 (2026-11-12
    security release).
  - **Not affected:** OpenSSH "SSHole" (CVE-2026-123158) only affects musl builds without PAM. NixOS uses glibc and
    PAM.

- **Old container images and system generations are now cleaned up.**
  - **Bug:** the weekly `podman system prune -f` reclaimed 0 B on every host. Apps pin images by digest, and a
    digest-pulled image keeps its repository name, so podman never counts it as dangling. Each pin bump left its old
    image behind. On 2026-11-12 the website box (`hetzner-fsn-20260710a`) hit 100% disk: 116 unused website images
    took 44 GB of its 75 GB. Nothing collected old NixOS generations either. That box had 192 of them and a 21 GB store.
  - **Fix, images:** the Podman and Docker prunes now run daily with `--all --filter until=72h`. That removes every
    image no container uses, except images built in the last three days. A pruned image is pulled again when a
    container needs it. The blue-green reconcile already pulls its target explicitly.
  - **Fix, generations:** `nix.gc` runs weekly with `--delete-older-than 14d`, and GRUB keeps at most 20 entries. The
    current generation is always kept, so the rollback window is two weeks.
  - **Overrides:** every value is `lib.mkDefault`. Discourse's own weekly docker prune is removed; it now uses the
    shared one from `modules/runtime/docker.nix`.
  - **Rollout:** the first nightly prune and weekly GC after deploy can free several GB on hosts with frequent pin
    bumps.

- **Quadlet containers restart when a secret file mounted into them changes.**
  - **Bug:** `restartChangedQuadlets` hashed a `.container` file and its `EnvironmentFile`s, but not a rendered
    secret mounted with `Volume=/run/secrets/...`. sops-nix rewrites such a file at the same path, so the container
    kept reading the old one through its bind mount. Alertmanager's config is one: the `severity="info"` route from
    v0.7.4 was on disk after the deploy, but Alertmanager kept running the old routes until it was restarted by hand.
  - **Fix:** regular files under `/run/secrets/` named in a `Volume=` line are now part of the hash. Only
    `/run/secrets`, because a file the app writes itself would restart it on every deploy.
  - **Rollout:** the first deploy with this version restarts each container that mounts such a file once, because
    its hash gains the file. Today those are Alertmanager and Forgejo (with commit signing on, which mounts
    `forgejo-signing-key`).

- **authentik: warn when the deployed version is behind upstream.**
  - **What:** `authentik-release-check.service` runs hourly on the authentik host (`releaseCheck.enable`, on by
    default when telemetry is configured). It compares the image tag's version with GitHub's releases and security
    advisories for goauthentik/authentik and pushes the result to the gateway.
    - **`AuthentikSecurityFix`** (critical; `AuthentikSecurityFixMinor` for medium and low): an advisory affects the
      running version. It names the advisory and the fixed release.
    - **`AuthentikPatchRelease`, `AuthentikFeatureRelease`** (severity `info`): a newer release on the running
      line, or a newer line.
    - **`AuthentikReleaseCheckStale`:** the check has not succeeded for 6h.
  - **Alertmanager:** a new route sends severity `info` once and then weekly, instead of every
    `alertRepeatInterval`.
  - **Advisory matching:** authentik lists a fixed version per maintained line. The running version is affected
    while it is older than its own line's fix, or older than every fix when its line is not listed (unmaintained,
    or the advisory predates it).
  - **Testing:** against live GitHub data.
    - **2026.8.5:** nothing to report.
    - **2026.8.1:** 5 high advisories, patch available.
    - **2026.5.6:** 5 advisories, patch and feature releases available.
    - **2025.12.3:** 23 advisories.
    - **Release candidates:** ignored.
    - **Config:** `vmalert -dryRun` passes, and `amtool check-config` passes on the rendered Alertmanager config.

- **authentik: a public API allowlist and an alert on admin changes.**
  - **Proxy, `deniedPathExceptions`:** a new per-service option. It lists prefixes inside `deniedPathPrefixes` that stay
    reachable, so a public route can deny `/api/` and allow only the API paths its public pages call. The deny router's
    rule becomes `host && (denied) && !(exceptions)`.
  - **Monitoring, `AuthentikAdminChange`:** a new vlogs alert for every authentik object change, impersonation or
    secret view that does not come through a flow. That covers admin-console and API work; sign-up and recovery run
    through the flow executor and do not count.
  - **Testing:**
    - **Proxy:** the deny rule with exceptions ran on a local Traefik 3.7.16, in front of an echo backend and in
      front of authentik 2026.8.5. A signed-in user's interface calls passed, and blocked paths returned 418.
      Path tricks (`//`, `..`, `%2e%2e`) also returned 418. Encoded slashes passed the rule, which a consumer closes
      with `entryPoints.<name>.http.encodedCharacters`.
    - **Alert:** `vmalert -dryRun` passes. On 30 days of real logs it matched exactly the 20 operator group changes,
      and none of the 87 self-service events.

- **Proxy: an edge can block abusive addresses automatically.**
  - **What:** `portablevps.proxy.tcp.autoBlock` (off by default).
    - **Kernel:** an iptables hashlimit drops new connections to the proxy port above `newConnectionsPerSecond` (50)
      per address, burst 200. It never applies on the mesh interface.
    - **fail2ban, `portablevps-proxy-limit`:** bans an address that hits `tcp.maxConnectionsPerIP` 10 times in 10m.
    - **fail2ban, `portablevps-proxy-flood`:** bans an address that opens more than 1500 connections in 5m. It reads
      Traefik's DEBUG JSON line per connection.
    - **Exceptions:** both jails ignore NetBird's range (`ignoreAddresses`); the host's sshd jail is untouched.
    - **Visibility:** a new `ProxyAddressBlocked` alert reports each ban, and Role — Edge gains a "Blocked addresses"
      log panel.
  - **Why:** the edge alerted on floods and limit hits, but blocking an address was a manual iptables command, and a
    client opening short connections under the per-IP concurrency limit was not slowed at all.
  - **Testing:**
    - The rendered jails, filters and firewall rule were inspected on a consumer edge; other hosts evaluate unchanged.
    - `fail2ban-regex`: the flood regex matched exactly the 2903 connection lines in 24h of real edge logs (5839
      lines) and extracts the client address, not the backend's. The limit regex extracts the address from Traefik's
      rejection line and ignores forwarding errors.
    - `vmalert -dryRun` passes; the build check caught an invalid escape in the first version of the alert.

- **Runtime: a removed quadlet app is stopped on switch instead of left running.**
  - **What:** the on-switch quadlet restarter (`modules/runtime/podman.nix`) stops `<name>.service` and forgets its
    hash when a hash file in `/var/lib/portablevps/quadlet-hashes` has no matching `.container` any more. This runs
    during activation, while the old generated unit is still loaded.
  - **Why:** quadlet units are generated, so `switch-to-configuration` does not manage them. Removing an app's
    `.container` left its container running, shown as "not-found active" after the next daemon-reload. Seen after
    both restore drills of 2026-11-08: once switched back to its own idle configuration, the spare kept running
    the source's `postgres` and `authentik-server`/`authentik-worker`. A server that drops an app in a role change
    has the same problem.
  - **Testing:**
    - The rendered activation script passes `bash -n` and shellcheck.
    - Live, on an idle spare: a fake orphan (a hash file plus a running unit of that name) was stopped by the deploy
      ("quadlet orphan-drill-test.service was removed -> stop"). Four stale hash files left by the drills were cleaned
      up, and no unit failed.

- **DR: restore, drill and migrate accept a healthcheck false positive at the switch, like deploy.**
  - **What:** `ServiceEnv.switchTo` judges a non-zero `nixos-rebuild switch` from the host's own record through the
    new `verifyFailedSwitch`, which `deploy` uses as well. A podman healthcheck that failed while its container was
    still starting, or a unit that failed during the switch and has since recovered, counts as a completed switch,
    with a warning. A unit that stays failed, a crash loop or a degraded host still fails. The restore path publishes
    no deploy outcome: a drill host runs another server's configuration, so it would land under that server's name.
  - **Why:** the first authentik drill (2026-11-08) failed at finalize with exit 4. The only failed unit was the
    healthcheck of `authentik-worker`, run seconds after the container started. authentik itself came up with zero
    restarts. `pvps server deploy` already tolerated this case; the restore path stopped before verifying anything.
  - **Testing:**
    - New tests: a healthcheck false positive at finalize is accepted (the transient is reset, no deploy report, the
      marker is still verified); a crash loop after finalize fails before verification; a drill passes through it,
      publishes its metric and takes the role back. All three fail with the old `switchTo`.
    - `deploy`'s own tests pass unchanged.
    - The authentik drill re-run with this build passed. The false positive did not recur in that run, so this path
      has no live run yet.

- **DR: a remote drill lends the spare the source's network role, picks the right key, and checks the apps run.**
  - **What:**
    - **Network role:** with a `[network]` API token and `--restore-server`, `pvps dr --mode remote` adds the spare's
      NetBird peer to the source's role groups right after the backup. It takes back exactly those groups on every
      exit path. `--no-network-role` turns this off.
    - **Key:** a spare that still runs the source's configuration (NetBird shows the source's hostname) is reached
      with the source's admin key from the first login.
    - **Apps:** after the marker checks, the drill waits up to two minutes for every unit `apps.target` wants to be
      running. Otherwise it fails with exit 71 and publishes no drill metric.
    - **Peer matching:** `network policy-sync` and `network sync` now match a declared server's peer by NetBird
      peer name first, and by hostname only as a fallback.
  - **Why:** the epistola-hq drill of 2026-11-08 failed at finalize. On the default-deny mesh the spare had no
    role groups, so it could not resolve the Forgejo registry and HQ's unit failed before anything was verified. The
    workaround, a policy-sync mid-drill, only worked because policy-sync matched peers by hostname. That same
    matching silently stripped a drill spare of its own groups. A re-run then burned a failed login on the spare's
    own key.
  - **Testing:**
    - Unit tests: lending happens after the backup and before the restore; take-back happens on success, on a failed
      restore and on a failed apps check; a failed take-back fails the drill; a partial lend is undone; the spare is
      found by name, not hostname; a missing group is refused.
    - Matching: a drill spare keeps its own groups in `PlanMembership`, and `FindPeer` prefers the name. The test
      fails with the old hostname-first order.
    - The apps check's script ran read-only on two live hosts (pass in about 0.1 s).

- **Monitoring: `ProxyEdgeSingleSourceFlood` gives the right blocking advice.**
  - **What:** the annotation now says to block the address in the host firewall, not with "a deny rule in the
    provider firewall".
  - **Why:** Hetzner Cloud Firewalls have only allow rules, so the old advice could not be followed there.
  - **Testing:** `vmalert -dryRun` on the log rules.

- **Monitoring: alerts for attack-shaped traffic, and an edge dashboard.**
  - **What:**
    - `rules/proxy-attack.yml`: `ProxyClientErrorSurge` (over 1500 4xx in 5m on
      one service, and over 20x its 7-day average) and `ProxyRequestSurge` (over
      5000 requests in 5m, and over 10x).
    - `rules-vlogs/authentik-logins.yml`: `AuthentikLoginFailuresFromOneAddress`
      (over 10 failed logins from one address in 15m) and
      `AuthentikLoginFailureBurst` (over 30 in total). Neither copies the typed
      username into the alert.
    - **Role — Edge** dashboard (`/d/pvps-edge`, generated by
      `grafana/generators/edge.py`).
    - `proxy_edge_tcp_connections_5m` now also carries `service_name`, so the
      dashboard can list edges the way the other role dashboards list services.
  - **Why:** the existing proxy alerts only catch a broken backend. A scanner,
    a flood or password guessing went unnoticed, and the edge had no dashboard.
  - **Testing:** the thresholds come from a week of epistola traffic (4xx: about
    2 per service per 5m, two scanner bursts up to 2354; requests: Forgejo
    averages 690 per 5m, the rest under 13) and a month of authentik logs (never
    more than 5 failed logins in 15m). Every rule and dashboard query ran against
    the live VictoriaMetrics and VictoriaLogs. `vmalert -dryRun` passes on both
    rule directories.

- **Monitoring: anomaly alerts for an edge proxy.**
  - **What:** new rule files `rules-vlogs/proxy-edge.yml` and `rules/proxy-edge.yml`:
    - `ProxyEdgeSingleSourceFlood`: one client IP opens over 1000 connections in 5m.
    - `ProxyEdgeConnectionSurge`: connections per 5m over ten times the host's
      own 7-day average, and over 600. Fed by the new recorded series
      `proxy_edge_tcp_connections_5m`.
    - `ProxyEdgeConnectionLimitHit`: the per-IP limit (`tcp.maxConnectionsPerIP`)
      refused a connection.
    - `ProxyEdgeForwardingErrors`: over 200 failed forwards in 5m.
    - `ProxyLogsSuppressed`: journald's rate limit is dropping Traefik's lines.
    - `ProxyOpenConnectionsHigh`: over 1000 TCP connections held open for 5m
      (needs `portablevps.proxy.metrics.enable`).

    The log rules match Traefik's DEBUG line per forwarded TCP connection, so
    they only see hosts that log at DEBUG, in practice an edge.
  - **Why:** the existing proxy alerts (`ProxyHigh5xxRatio`,
    `ProxyHighLatencyP95`) catch a broken backend, not a scan or a flood, and
    an SNI-passthrough edge produces no HTTP metrics for them to work on.
    Nothing watched the one host that faces the internet.
  - **Testing:** every LogsQL expression ran against a live VictoriaLogs holding
    a week of edge logs; the thresholds sit well above that week's peaks (367
    connections from one IP in 5m, 25 errors). The label set of
    `traefik_open_connections` was checked in a live VictoriaMetrics.
    The build now runs `vmalert -dryRun` on the log rules as well, not only
    the metrics rules, so a LogsQL syntax error fails the build instead of
    stopping vmalert-logs.

- **Security: host hardening defaults, and opt-in HSTS on public routes.**
  - **What:** every host now:
    - **sshd:** admits only `admin` (`AllowUsers`), with no TCP, agent or
      stream-local forwarding; keyboard-interactive auth follows
      `passwordAuthentication` (off on cloud hosts).
    - **sysctls:** ignores and never sends ICMP redirects.
    - **resolved:** turns off LLMNR and mDNS, which listened on every interface,
      the public one included.

    Everything but the sshd settings is `mkDefault`. New
    `portablevps.proxy.hsts` (`enable`, `maxAge` = one year, `includeSubDomains`,
    `preload`) adds a Strict-Transport-Security header to every public HTTP
    route. A route's `extraRouterConfig.middlewares` is now appended to the
    module's own middlewares (retry, HSTS) instead of replacing them.
  - **Why:**
    - **sshd:** nothing in portablevps tunnels through an admin session
      (`nixos-rebuild` and `nix copy` use the session channel), so forwarding
      only helped a stolen key pivot into the mesh.
    - **HSTS:** stops an on-path attacker from downgrading a returning visitor.
    - **middlewares:** a service with its own middleware silently lost the
      retry one.
  - **Testing:** Python tests, `go test` and `nix flake check`. A consumer fleet
    of 14 servers evaluates, with the rendered sshd settings, sysctls, resolved
    settings and router middleware lists inspected; a service's own middleware
    now sits next to HSTS. The rollout starts with one canary host and checks
    `pvps ssh` and a deploy there first.

- **Security: an edge entry point so a layer-4 edge can no longer reach internal routes.**
  - **What:** `portablevps.proxy.edgeEntryPoint` (`enable`, `name`, `port`
    8443, `trustedIPs`) adds a second Traefik entry point on a backend. It
    opens on the mesh interface, carries only the routes whose visibility is
    not `internal` (with their deny routers), and believes PROXY protocol
    headers from `trustedIPs` only. On the edge side, a TCP service's new
    `proxyProtocol = 1 | 2` sends the header through a generated
    `proxy-protocol-v<N>` servers transport, and
    `portablevps.proxy.tcp.maxConnectionsPerIP` adds an `inFlightConn` limit
    to every TCP route.
  - **Why:** an SNI-passthrough edge forwards by SNI, but the backend's Traefik
    routes by the HTTP `Host` header, and nothing ties the two together. From
    the internet, `SNI=auth.example.com` plus `Host: <internal admin name>`
    reached a mesh-only admin route on the same backend. (Observed on a
    consumer fleet: authentik's admin console, guarded only by its login.)
    The backends also saw every public client as the edge's mesh address,
    which made per-client throttling and audit attribution impossible.
  - **Testing:** a local Traefik 3.7.16 edge and backend. Public traffic
    through the edge reaches the app with the real client address. A public
    SNI with an internal `Host` gets 404. A deny path stays denied. A client's
    forged `X-Forwarded-For` is replaced. The internal route still answers on
    the mesh entry point. With the limit set to 2, the third simultaneous
    connection from one address is closed. A consumer fleet of 14 servers
    evaluates, with the generated routers and transports checked.

- **Feature: `pvps init` scaffolds a consumer repository.**
  - **What:** `pvps init [directory] [--server <name>] [--flake-url <url>]`
    writes the server template embedded in the CLI: `flake.nix`,
    `servers/<name>.nix`, `portablevps.toml` with `default_server`, a
    `mise.toml` pinning `pvps`/`sops`/`age`, `.sops.yaml`, `.gitignore` and a
    README. Existing files are never overwritten (an existing `.gitignore`
    only gets the `.local/` rules appended), the directory may be a
    subdirectory of an app repository, and a release build pins the flake
    input and `mise.toml` to its own tag. `--json` lists each file's action.
    `templates/server` is now the embedded template rendered for `example`;
    a test keeps the two identical.
  - **Template fixes:** `.sops.yaml` starts with no rules — its catch-all
    placeholder rule matched first and shadowed the per-server rules
    `pvps secret init` appends. The server file uses the per-server
    conventions of `pvps key generate` / `pvps secret init`
    (`keys/servers/<name>-admin.pub`, `secrets/<name>.yaml`), and the README
    no longer points at a nonexistent `preflight` command. `secret init`
    writes into an empty `creation_rules: []` in block style.
  - **Why:** the only way to start a consumer was `nix flake init -t`, which
    needs Nix, cannot name the server, and produced a `.sops.yaml` that broke
    the CLI's own secret workflow.
  - **Testing:** Go tests for rendering, name validation, release pinning,
    no-overwrite/.gitignore patching, template parity and the sops flow-style
    upsert; end to end, `init` into a subdirectory of a fresh git repository,
    then `secret init`, `key generate` and `doctor --server` (flake evaluates).

- **Chore: component updates (2026-11-07).**
  - **What:** Forgejo 16.0.6 → 17.0.1; Grafana 13.0.1 → 13.3.0; Alertmanager
    v0.32.1 → v0.34.2; VictoriaMetrics and vmalert v1.144.0 → v1.155.0;
    VictoriaLogs v1.50.0 → v1.53.0; the nginx example image 1.27.3 → 1.30.6.
    `flake.lock`: nixos-26.05 to 2026-11-05 (kernel 6.18.60, OpenSSH 10.6p1,
    Traefik 3.7.16, Podman 5.8.9), nixos-unstable to 2026-11-03 (NetBird
    0.82.0; PostgreSQL stays 18.6), and sops-nix.
  - **Why:** Forgejo 16.0 reached end of life on 2026-10-29. The rest had
    fallen two to eleven releases behind.
  - **Upgrade notes:** Forgejo 17 is a major release, and an older binary
    refuses a database that 17 has migrated, so take a backup before
    deploying. Afterwards run `forgejo doctor check --all`. Action-run
    webhook events are deprecated in 17. VictoriaLogs ≥ 1.51 (whose parser
    vmalert ≥ 1.147 bundles) rejects a filter pipe that lacks `filter`
    (`foo | bar`), so a consumer's own vlogs rules and dashboard queries must
    use `foo | filter bar`. The VictoriaLogs image is now distroless (no
    shell). From v0.34, Alertmanager sends no CORS headers by default and
    splits `reason="clientError"` into `authError` and `rateLimited`.
  - **Testing:** shell, Python and `nix flake check`. Every LogsQL query in
    the built-in rules and dashboards, plus the 54 in a consumer fleet's
    dashboards, run against VictoriaLogs v1.53.0: 65 checked, none failed.
    `vmalert v1.155.0 -dryRun` on `rules/`, `rules-vlogs/` and a consumer's
    app alerts passes, and a deliberately old-syntax rule is rejected. All 14
    servers of a consumer fleet evaluate.

- **Feature: record a server's public addresses (`placement.publicIPv4` / `publicIPv6`).**
  - **What:** two optional, typed placement fields beside `serverType` and
    `location`. `server list` shows them as `PUBLIC IPV4` / `PUBLIC IPV6`
    columns (`-` when unrecorded), and `server list --json` carries them as
    `publicIPv4` / `publicIPv6`. A pasted CIDR or hostname fails evaluation.
    The server template now binds `placement` once and reuses it for
    `info.placement`, so the two copies cannot drift.
  - **Why:** nothing recorded which machine owned which public IP. The tool
    reaches hosts by mesh name and `server install` takes its target on the
    command line, so an address seen in a provider invoice, an abuse report or
    a log could only be traced by SSHing round the fleet or digging through old
    install logs. The fields are informational: nothing connects to them.
  - **Testing:** Go tests for parsing and for the table and JSON output of
    `server list`; a consumer fleet of 14 servers evaluated with the addresses
    read from each host, and with a CIDR value to check it is refused.

- **Feature: role dashboards for Traefik, PostgreSQL and JVM / Spring Boot.**
  - **What:** three built-in Grafana dashboards, each about one service chosen
    at the top (`service`, listing only services that ship that role's
    metrics; `host`, narrowed to it, All by default), so every fleet gets them:
    *Role — Traefik* (`pvps-traefik`: availability, status classes, latency,
    a table of routers with rate, error ratios and p95, backend services and
    server health, entrypoints and open connections, TLS versions, certificate
    days left per CN, configuration reloads), *Role — PostgreSQL*
    (`pvps-postgres`: connections against max, transactions, cache hit, tuples,
    index against sequential scans, deadlocks, temp files and checkpoints,
    database, table and index sizes, a table of every table with dead rows,
    writes, scans and vacuums, the background writer, the container, and the
    postgres log from VictoriaLogs) and *Role — JVM / Spring Boot* (`pvps-jvm`:
    heap and non-heap by pool, heap after GC, allocation, GC pauses, threads
    and states, CPU, open files and classes, the Hikari pool, HTTP server
    requests by status, outcome and endpoint, Tomcat sessions, executors,
    scheduled tasks and Logback events). They are generated by Python scripts
    in `apps/monitoring/grafana/generators/`, committed beside the JSON.
  - **Why:** the fleet dashboards stop at the host and its containers; what
    a proxy, a database or a Java application is doing needed a dashboard per
    consumer. Links such as `/d/pvps-traefik?var-service=hq` now reach one for
    any service.
  - **Testing:** every query was run against a live fleet's VictoriaMetrics
    with the service substituted: Traefik for five services, PostgreSQL for the
    one that ships it (and empty for one that does not), JVM for a Spring Boot
    application. HTTP server request panels could not be checked: the
    application at hand publishes no `http_server_requests_seconds_*`. The
    LogsQL queries were run against VictoriaLogs.

- **Feature: an application's own metrics and alerts.**
  - **`portablevps.telemetry.prometheusTargets`:** Prometheus endpoints of the
    applications a host runs, by job name. The host's collector reads each on
    loopback beside the proxy's and pushes the series with the rest of its
    telemetry, so they carry `host_name` and `service_name` and nothing on the
    mesh scrapes a host. A target off loopback fails the build, and so does a
    job named `traefik` on a host whose proxy has metrics on.
  - **`portablevps.apps.monitoring.extraRules`:** vmalert rule files of the
    applications, by name, mounted as `extra-<name>.yml` beside the built-in
    rules.
  - **Rules are checked when built:** the rules directory is parsed with
    `vmalert -dryRun`, so a broken rule fails the build. Before, vmalert would
    refuse to start on it and every alert would stop.
  - **Testing:** both options evaluated in a consumer flake: the collector's
    receiver holds the proxy and the application target, and the vmalert unit
    mounts the extra file. The built-in rules and a consumer's pass the dry-run
    together, and a broken expression exits 255.

- **Fix: Forgejo upstream copies get upstream's default branch.** A copy's
  first sync pushed all refs at once, and Forgejo, which registers a push's
  branches asynchronously, made an empty repository's first registered branch
  its default instead of the one it was created with: in practice an arbitrary
  feature branch. That put scheduled workflows on the wrong branch and would
  make the sync fail once upstream deleted that branch.
  - **The sync** now pushes the default branch of an empty copy on its own,
    waits until Forgejo reports it as the default, and only then pushes the
    rest.
  - **`forgejo-provision`** switches an existing copy whose default branch
    differs from upstream's, which repairs copies that are already wrong and
    follows upstream when it changes its own.
  - **Testing:** against a throwaway Forgejo 16.0.5, a 403-branch push into an
    empty repository reproduced the wrong default. The integration test syncs
    an upstream with 300 branches sorting before `main`, and repairs a copy set
    to the wrong branch (which provisioning before this fix leaves wrong). The
    existing cases still pass: refused developer pushes, rebased and deleted
    branches, and a rewritten `main` refused.

- **Fix: a crashed backup no longer blocks weekly maintenance for good.**
  - **What happened:** a restic run that dies leaves its lock in the
    repository. Hourly backups share their locks and keep working, but
    maintenance (`forget --prune`, `check`) needs an exclusive lock and failed
    every week, silently. In the Epistola fleet, two repositories had a lock
    from 2026-07-10 that blocked maintenance until 2026-10-26: no retention,
    about 2,500 extra snapshots each, and no integrity check.
  - **Now:** maintenance runs `restic unlock` first, inside the host's backup
    `flock`. `unlock` removes only stale locks (dead process on this host, or
    not refreshed for 30 minutes; a live restic refreshes every 5), so a
    restore reading the repository from another host keeps its lock.
  - **Alerts:** a successful run pushes
    `portablevps_backup_maintenance_timestamp_seconds`.
    `BackupMaintenanceStale` fires when it is between 8 and 30 days old, and a
    generated `BackupMaintenanceMetricAbsent` per `backupHosts` entry fires
    when a host has reported none in 30 days, or ever. So one condition never
    raises both. Both are warnings. The expressions were checked against
    VictoriaMetrics v1.144.0 with hosts last maintained 2 and 9 days ago and
    never.
  - **Rollout:** no host has the metric yet, so `BackupMaintenanceMetricAbsent`
    fires for every backup host until its next weekly run. Start
    `portablevps-backup-maintenance.service` once on each backup host after
    deploying to avoid that.


- **Fix: `forgejo-provision` no longer fails at boot.** It waited only until
  Forgejo's CLI could reach the database, then called the web API, which at
  boot is not listening yet. On 2026-10-26 the curl was refused 160 ms before
  Forgejo opened port 3000, and the unit stayed failed until it was restarted.
  The wait loop now also needs `/api/healthz` to answer.

- **Deploys refuse a stale or dirty checkout.** `server deploy`, `server
  repurpose`, `service migrate` and `service restore` build the local checkout.
  They now first refresh the remote's default branch (`origin/HEAD`, else
  `origin/main`, with a 30 s timeout that only warns). They refuse (exit 65)
  when the checkout is behind that branch or has uncommitted changes to tracked
  files in the project. `--allow-stale` overrides, and `--dry-run` only warns.
  Unpushed commits warn, because a self-upgrading host reverts them.
  - **Why:** on 2026-10-22 an operator deployed authentik from a checkout 8
    commits behind main, just after merging a PR. That rolled the host back to
    July's nixpkgs and authentik 2026.5.2, on a database 2026.8.5 had already
    migrated.
  - **Checks run first:** they come before any SSH, 1Password lookup or
    destructive-target prompt, so a refusal costs seconds.
  - **Testing:** the tests use real git repositories (behind, ahead, dirty
    inside and outside the project, staged, untracked, no `origin/HEAD`, a
    detached worktree, a failed fetch).

- **Fix: a portablevps commit no longer changes every host's system.** The
  break-glass watchdog referenced its bundled `nl.zone` file by its path
  inside the portablevps source tree. That made the whole source tree part of
  every host's system. Any commit, even a CLI or docs-only one, gave every
  server a new generation: self-upgrading hosts switched for nothing, and
  hand-deployed hosts looked out of date. The watchdog now copies only the
  zone file into the store. The first deploy after this changes the watchdog
  once; after that, only changes that matter to a host change it.

- **authentik: `baseUrl` option.** `portablevps.apps.authentik.baseUrl`
  (default `null`) renders `AUTHENTIK_WEB__BASE_URL`. authentik 2026.8 copies it
  into the tenant's base URL setting at startup when that setting is still
  empty; with neither it nor a host on the embedded outpost, authentik logs a
  "Base URL is not configured" deprecation. A configured base URL becomes
  required in a later release. Setting the option changes the env file, so both
  authentik containers restart once on that deploy.

- **CLI: release builds pin `nixos-rebuild` and `nixos-anywhere`.** The
  GoReleaser build now bakes in the exact `github:NixOS/nixpkgs/<rev>` and
  `github:nix-community/nixos-anywhere/<rev>` from `cli/flake.lock`, as the
  nix build already did. Released binaries up to 0.3.0 ran
  `nix run nixpkgs#nixos-rebuild`, which resolves through the operator's flake
  registry (nixpkgs-unstable HEAD). That nixos-rebuild broke deploys on
  2026-09-30, and operators had to pin the registry by hand with
  `NIX_CONFIG="flake-registry = …"`. A release build without the pins now
  fails, and CI checks that the built binary carries them
  (`cli/scripts/tool-flake-refs.sh`, `verify-tool-flake-pins.sh`).
  `pvps doctor` reports which nixos-rebuild a binary uses.

- **CLI: finds `nix` when it is not on `PATH`.** If the shell didn't source
  the Nix profile, pvps now looks in `/nix/var/nix/profiles/default/bin`,
  `~/.nix-profile/bin` and `/run/current-system/sw/bin`. It adds the first one
  that has `nix` to its own `PATH`, so `nixos-rebuild`'s own `nix` calls work
  too. `pvps doctor` warns when it had to.

- **`pvps server deploy --backup-first`.** It runs the server's backup (as
  `pvps backup run`) before switching, and deploys nothing if the backup
  fails. A server without `portablevps-backup.service` is refused with exit
  78, rather than deployed without the backup you asked for. The flag can't be
  combined with `--dry-run`.

- **Fix: a deploy whose SSH session drops mid-switch is judged by the host.**
  A switch that restarts NetBird drops the mesh SSH session it runs over, so
  `nixos-rebuild` exited 255 and the deploy reported FAIL, though the host
  finished the switch. Now the CLI reconnects with bounded retries and the
  real admin key, so no fail2ban strikes. It reads the switch's outcome from
  the host's journal and `/run/current-system`. The transient switch unit is
  garbage-collected, so its `Result` no longer exists by then. It passes only
  when the host finished switching to the new generation.

- **Fix: a switch that exits 4 but converges passes with a warning.** Exit 4
  means the switch applied but a unit failed. It used to pass only when every
  failed unit was a podman healthcheck false-positive. Now it also passes when
  nothing is failed any more and the host stays `running`, with nothing in
  auto-restart, across several samples. That covers units that failed once
  during the switch and recovered through their own `Restart=`; the warning
  names them. On 2026-10-22 authentik's upgrade hit this: the NetBird
  Postgres proxy exited 143 on stop, and authentik's containers hit a podman
  exit-file race. A crash loop, a degraded host, or a unit that stays failed
  still fails the deploy.

- **Fix: `pvps server reboot` tolerates the podman healthcheck
  false-positive.** A container whose healthcheck fires inside its start
  period during boot left a failed transient unit, so a good reboot FAILed.
  The reboot now verifies it the same way deploy does: tolerated only if the
  container then reports healthy, then reset and reported as a warning. The
  check is shared with deploy.

- **Inputs updated (2026-10-22).** nixpkgs `nixos-26.05` 2026-07-24 →
  2026-10-21 (Linux 6.18.39 → 6.18.57, OpenSSH 10.4p1 → 10.5p1, OpenSSL
  3.6.3 → 3.6.5, systemd 260.2 → 260.5, Traefik 3.7.6 → 3.7.13, Podman
  5.8.2 → 5.8.8, Nix 2.34.8 → 2.34.9). `nixpkgs-netbird` (NetBird 0.73.1 →
  0.81.2) and `nixpkgs-postgres` (PostgreSQL client tools 18.4 → 18.6) move to
  the 2026-10-20 `nixos-unstable`; disko and sops-nix to their current heads.
  The new kernel only runs after a reboot, and `autoUpgrade` never reboots.

- **authentik 2026.8.5** (was 2026.5.2), pinned by digest. From 2026.8 the
  server trusts `X-Forwarded-*` only from `trustedProxyCidrs`; the default list
  already covers a proxy on loopback or the NetBird range. The migrations are
  one-way: going back to 2026.5 means restoring the database.

- **PostgreSQL image pinned to 18.6 by digest** (was the floating
  `postgres:18`). Podman never re-pulls a tag it already has, so each host
  stayed on whatever 18.x it pulled first. A changed pin restarts the
  container on switch.

- **Forgejo 16.0.6** (default image, was 16.0.5). It is a security release:
  it closes Actions' fork-PR protections being skipped for
  `pull_request_review` events, and leaks of label and release metadata
  through the API. It also has bug fixes. Not 17.0.0: Forgejo advises against
  upgrading to it while an issue that blocks pushes and merges is open. The
  signed-commit tests pass on 16.0.6 unchanged.

- **Fix: a secret-only change now restarts its container on the same deploy.**
  - **Cause:** `restartChangedQuadlets` hashes each `.container` and its
    `EnvironmentFile`, and was ordered only after `etc`. Activation snippets
    otherwise run alphabetically, so it ran before sops-nix's `setupSecrets`.
  - **Symptoms:** a change to a sops-rendered env file was hashed in its
    previous version, so the container restarted one deploy late. A
    definition that mounts a newly added secret was restarted before that
    secret existed.
  - **Now:** the step runs after `setupSecrets` wherever that exists.
  - **On rollout:** a host that still has such a pending env change restarts
    that container once, on its first deploy with this fix.
- **Fix: Forgejo's signing key no longer breaks activation.** Its sops
  template named `forgejo.service` in `restartUnits`. Quadlet generates that
  unit, and `switch-to-configuration` refuses a unit it has no file for
  (`Failed to open unit file .../forgejo.service`). A real rotation changes
  `signing.publicKey`, and with it the `.container`, so Forgejo still
  restarts.

- **Forgejo: signed commits on every default branch.** Four new options of
  `portablevps.apps.forgejo`, described in `docs/forgejo-signed-commits.md`:
  - **`requireSignedCommits`** protects every repository's default branch
    with "require signed commits", from a timer, so new repositories are
    covered without a deploy. It is additive: an existing rule only gets the
    flag, and nothing is removed. Archived repositories, pull mirrors and
    upstream copies are skipped, as is `exclude`. It lists repositories per
    owner: the admin's repository search misses private repositories of
    organizations it does not own.
  - **`signing`** gives Forgejo an SSH key from sops, so merges, web and API
    edits and initial commits are signed. The merge rules leave out Forgejo's
    default `twofa`: SSO accounts have no Forgejo 2FA, so with it no merge was
    ever signed. `forgejo-provision` fails if the configured public key does
    not belong to the private key.
  - **`mailer`** sends mail through an SMTP relay, for notifications and for
    confirming an address a user adds. A commit only counts as verified for
    an address that is active on the signer's account, and without
    confirmation any added address was active at once. Accounts created by
    OIDC auto-registration still need no mail.
  - **`commitBots`** are local accounts with write access, a token stored as
    an Actions secret on their repositories, and a key that makes Forgejo sign
    what they commit through the API. Forgejo's own Actions token cannot push
    to a protected branch at all.
  - **Mail and signing settings are now written in both states.** The image
    persists them in `app.ini`, so turning a feature off overwrites what
    turning it on wrote. With everything off: `[mailer] ENABLED = false` and
    `[repository.signing] SIGNING_KEY = none`.
  - **Tested** against Forgejo 16.0.5 with mailpit (39 checks). Refused:
    unsigned pushes, keys that are not verified, unconfirmed committer
    addresses, force pushes, and squashing an unsigned PR. Signed by Forgejo:
    merges and squashes of signed PRs, and bot commits through the contents
    API. Mail went out over STARTTLS with authentication, from the configured
    sender: a confirmation for an address added in the web UI, and PR
    notifications.

- **Self-upgrade from a Forgejo or Gitea repo.** New
  `portablevps.autoUpgrade.tokenFormat = "git-token-header"` hands
  `tokenSecret` to git as an `Authorization: token` header, scoped to
  `https://<tokenHost>/`, so a box can pull a private `git+https:` flake. The
  default, `access-tokens`, is unchanged (GitHub). Verified with nix 2.34.8
  against Forgejo 16: the fetch fails without the header and succeeds with it.

- **PostgreSQL metrics.** New `portablevps.postgres.metrics.enable` makes the
  host's OTel collector scrape the cluster (the contrib `postgresql`
  receiver): connections, transactions, cache hits, database and table sizes,
  row churn, dead rows, scans, deadlocks, temp files and checkpoints. Opt-in;
  hosts that leave it off are unchanged.
  - **Least privilege:** it connects as `portablevps_monitor`, holding only
    `pg_monitor` plus `CONNECT` on the cluster's databases, with
    `CONNECTION LIMIT 10`. The password is generated on the box
    (`/var/lib/portablevps/postgres-monitor.env`, root only) and reconciled on
    every activation.
  - **Tested** against postgres:18, otelcol-contrib 0.151.0 and
    VictoriaMetrics v1.144.0 with Prometheus naming. A limit of 3 connections
    was too few: the receiver opens several at once.
    `postgresql.database.locks` stays off because it mostly reports the
    scraper's own catalog locks.

- **Consumer Grafana dashboards.** New
  `portablevps.apps.monitoring.grafana.extraDashboards.<name> = ./file.json`
  provisions a consumer's own dashboards next to the built-in fleet ones. The
  build fails on invalid JSON or a missing `uid`, and an assertion rejects a
  name that collides with a built-in dashboard.

- **Fix: upstream copies no longer issue a new sync-bot token on every
  deploy.** `provision-upstream-copies.sh` validated the stored token with
  `GET /user`, which needs `read:user`. The token deliberately has only
  `write:repository`, so the check always got 403. Every `forgejo-provision`
  run therefore issued another token and left the previous ones valid.
  - **Now:** the check uses `GET /repos/search?limit=1`, which is within the
    token's scope and works before any copy exists.
  - **Tested against Forgejo 16.0.5** with sign-in required and restricted
    users: two provisionings issue one token (unchanged, one in the database),
    and a corrupted token is still re-issued.
  - **Tokens already issued** by earlier deploys stay valid until removed by
    hand.

- **Forgejo package publishers: CI can publish packages.** Forgejo's
  automatic Actions token can't publish packages, and Forgejo has no
  `permissions: packages: write`. New
  `portablevps.apps.forgejo.organizations.<org>.packagePublisher.enable`
  gives the org a local bot (`<org>-packages`) in a `package-publishers` team
  that only grants `repo.packages` = write.
  - **Token:** the bot's `write:package` token lives in
    `/var/lib/portablevps/forgejo-package-publishers` (not backed up). It is
    re-issued only when missing or invalid.
  - **Org Actions:** the token is written to the org's secrets as
    `PACKAGES_TOKEN`, and the bot's name to its variables as
    `PACKAGES_USER`, on every run, so both self-heal.
  - **Tested against Forgejo 16.0.5:**
    - provisioning, then publishing with the token (201);
    - an idempotent re-run, with the token unchanged;
    - a deleted secret restored;
    - a corrupted token re-issued and working;
    - the bot refused on another org (401) and unable to read the org's repos.
  - **Docs:** `docs/forgejo-package-registry.md` (registry addresses, the bot,
    workflow examples for Docker, npm and Maven, limitations).

- **Forgejo upstream copies: a repository that follows an upstream and can
  still carry private branches.** New
  `portablevps.apps.forgejo.upstreamCopies."<owner>/<repo>" = { upstream; privatePrefix ? "internal/"; }`,
  plus `upstreamSync.{botUsername, interval}`.

  A pull mirror is read-only as a whole, and Forgejo 16's branch protection
  can't express "everything is upstream's except `internal/**`": a `**` rule
  overrides a more specific one, and there are no rule priorities. So this
  combines three pieces:
  - **Sync.** A `forgejo-upstream-sync` timer (every 5 minutes by default)
    copies branches and tags from the upstream, read anonymously.
    - The default branch and tags move fast-forward only. A rewrite upstream
      fails the run loudly instead of rewriting history here.
    - Other branches follow upstream exactly, including rebases.
    - Deletions are copied.
    - The private prefix is never fetched, pushed or deleted.
    - Only changed refs are pushed. One failing copy doesn't stop the others.
    - The bot's token reaches git through `GIT_CONFIG_*` environment
      variables, never argv.
  - **Hook.** A `pre-receive` hook, installed in the repo's
    `hooks/pre-receive.d` (still honoured by Forgejo 16's central hooks):
    - Only the sync bot may move upstream-owned refs.
    - Everyone else may only push under the private prefix. This also covers
      merges done in the web UI.
    - The bot may never touch the private prefix.
  - **Provisioning.** `forgejo-provision` creates the local bot (no SSO, a
    random password nobody knows) and its token. The token is kept in
    `/var/lib`, outside the backups, and re-issued if missing or invalid.
    Provisioning then creates missing repositories with upstream's default
    branch, and refuses an existing pull mirror, which can't take pushes. It
    gives the bot write access and installs the hook.

  Tested against Forgejo 16.0.5 with a local upstream:
  - first sync;
  - developer pushes to the default branch and other branches refused, and to
    `internal/` allowed;
  - new, rebased, deleted and tagged refs copied, with `internal/` untouched;
  - an upstream rewrite of the default branch refused while other refs still
    applied;
  - an upstream `internal/` branch not copied;
  - re-runs idempotent.

  The three scripts are shellcheck-clean.

  Documented in `docs/forgejo-upstream-copies.md` (configuration, sync and hook
  rules, the developer workflow, provisioning, removal and limitations). The
  design is in ADR 0005. A runbook entry, "Forgejo Upstream Copy Sync Failing",
  covers the rest; its recovery for a deliberate upstream rewrite was run
  against the test instance.

- **Fix: `server adopt --password` now reaches the password prompt.** The
  password bootstrap ran `sshpass ssh …` without restricting authentication.
  So ssh first offered every key the agent holds, including an `IdentityAgent`
  set in `~/.ssh/config` such as 1Password's. With more keys than the host's
  `MaxAuthTries` (6), sshd disconnected with "Too many authentication failures"
  before the password was tried, which made adopt unusable for anyone with a
  well-stocked agent. Observed adopting a fresh Leaseweb VPS on 2026-09-28.

  The password path now passes `PubkeyAuthentication=no`, `IdentityAgent=none`,
  `IdentitiesOnly=yes` and
  `PreferredAuthentications=password,keyboard-interactive` ahead of the other
  options; ssh takes the first value it sees. The initial-key and agent paths
  are unchanged. Unit tests cover both.

- **Runner jobs find the Docker daemon without per-workflow configuration.**
  New `portablevps.apps.forgejoRunner.jobEnv` sets environment variables in
  every job (the runner's `runner.envs`).

  When jobs share the host network, the default sets
  `DOCKER_HOST=tcp://127.0.0.1:2375`, the Docker-in-Docker sidecar. So
  Testcontainers, `docker build` and similar tools just work, and workflows
  stay portable across runners. Before, each workflow had to hard-code this
  runner's layout. On any other network the default is empty, because the
  sidecar's loopback address isn't reachable from a job there.

  This grants no new access: with host networking, jobs could already reach
  the sidecar.

  Tested:
  - The rendered runner config contains `runner.envs.DOCKER_HOST` on a
    host-network runner.
  - With `container.network = "bridge"` the default evaluates to `{}`.

- **`network policy-sync` now reconciles people and group membership, not
  only policies.**
  - **People:** the fleet's `.#netbird` output gains `users`
    (`{ "<email>" = [ groups ]; }`). Each declared user's NetBird
    `auto_groups` become their unmanaged groups plus their declared ones, and
    undeclared users lose managed groups.
  - **Managed groups:** every group named by a policy, a server's
    `netbird.groups` or a user. policy-sync sets each one's membership to
    exactly the declared servers' and users' peers and removes anything else,
    so a role change or an offboarding takes access away. NetBird's `All` and
    console-made groups are never touched.
  - **`--dry-run`:** reads the account and prints every group, policy, user
    and `Default` change it would make. Policies that already match report
    `unchanged` instead of being rewritten on every run.
  - **Recovery:** `disableDefaultPolicy = false` now **re-enables** NetBird's
    `Default` policy. Before, the code could only disable it, so the
    documented lockout recovery did not work.
- **`network sync <server>` removes the peer from managed groups it no longer
  declares.** Before, it only ever added, so a repurposed server kept its old
  role's access. Seen live: an Authentik box still in `website`.
- The legacy Python `task cloud:netbird-policy-sync` still reconciles
  policies only. It ignores `users` and membership, so use
  `pvps network policy-sync`.

- **Forgejo 16.0.5 and Forgejo Runner 13 are the new defaults** (were 15.0.4
  and 12). The upgrade was rehearsed on PostgreSQL 18:
  - 15.0.4 was provisioned like production (orgs and teams through
    `provision-orgs.sh`, an OIDC source with group mapping, a private repo),
    then swapped to 16.0.5 on the same data.
  - The migrations ran cleanly and everything survived.
  - Anonymous access is still refused.
  - Re-provisioning is a no-op.
  - All the CLI commands `forgejo-provision` uses still work:
    `change-password --must-change-password=false`, `update-oauth` with the
    group flags, `generate-runner-token`, `generate-access-token`.
  - Runner v13.2.0 registers against 16.0.5.

  Upgrade notes:
  - **Forgejo 16:** the Docker image no longer defaults
    `REVERSE_PROXY_TRUSTED_PROXIES` to `*`. That only matters for
    reverse-proxy authentication; the proxy here reaches Forgejo from
    loopback. 16 also adds a cancel-run API
    (`POST /repos/{owner}/{repo}/actions/runs/{id}/cancel`) and job-log
    download.
  - **Runner 13:** requires Docker ≥ 25 (the DinD sidecar is 28), and drops
    `container.network_mode` (the module uses `container.network`) and the
    `GITEA_*` environment variables (unused).
  - **Runner 13 is stricter about workflows.** Invalid expressions and invalid
    matrices now fail the job, and `::set-output`, `::add-path` and
    `::set-env` are gone; use `$FORGEJO_OUTPUT`, `$FORGEJO_PATH` and
    `$FORGEJO_ENV`.
- **Restore drills no longer let the restore host back up into the source's
  repository.** `pvps dr --mode remote` leaves the restore host running the
  source's configuration, including its backup timers. Those timers are
  `Persistent`, so they fired within seconds of the drill's finalize switch,
  before PASS. On the Epistola Forgejo drill (2026-09-27) the spare's backup
  had computed a PostgreSQL incremental and was inside restic when it was
  stopped by hand.

  Now `RestoreOpts.Drill` makes the drill write the drilled server's name to
  `/var/lib/portablevps/restore-drill-host` while the host is still in restore
  mode, before any timer is armed. `portablevps-backup`, `-maintenance` and the
  immutability probe gain an `ExecCondition` that skips the run while that file
  names the host's own `portablevps.server.name`.

  The guard disarms itself when the spare is switched back to its own
  configuration, because the name no longer matches. A real restore
  (`service restore`) deletes the file at the same step, so a guard left by an
  earlier drill can never silence a genuinely recovered server.

  Tested in two places:
  - Go unit tests cover guard-before-finalize and clear-on-real-restore.
  - The generated guard script, taken from an evaluated host, skips only for
    its own name, and runs with no file, another server's name, or an empty
    file.

- **Fix: Forgejo's break-glass admin is no longer forced to change its
  password on every deploy.** `forgejo-provision` re-applied the sops password
  with `forgejo admin user change-password`, which defaults to
  `--must-change-password=true`. Forgejo then answered every API call as that
  user with 403 ("You must change your password"), which broke the new org and
  team provisioning on its first real deploy. It also meant a break-glass login
  demanded a new password first. It now passes `--must-change-password=false`,
  reproduced and verified against Forgejo 15.0.4.

- **Forgejo can take its roles from the identity provider.** New
  `portablevps.apps.forgejo.oidc.{groupClaimName,adminGroup,restrictedGroup,groupTeamMap,groupTeamMapRemoval}`
  are passed to the OAuth2 login source, so an IdP group can make someone a
  site admin or put them in an org team at every login, and with removal on,
  taking the group away in the IdP takes the team away at the next login. Setting
  `adminGroup` also revokes site admin from SSO users outside the group. The
  flags are always passed, empty values included, so that unsetting an option
  also clears it on `update-oauth` instead of leaving the old value behind.

  The teams a map points at have to exist, so the new
  `portablevps.apps.forgejo.organizations.<org>.teams.<team>` declares them:
  visibility, per-unit access (`units_map`: code, issues, pulls, releases,
  packages, actions, …), "all repositories" and "may create repos".
  `forgejo-provision` upserts them through the API as the break-glass admin
  (`apps/forgejo/provision-orgs.sh`). The password goes to curl through a 0600
  config file, not argv. It is additive: undeclared orgs and teams are never
  deleted, and assigning repositories to teams is left to the operator. Tested
  against Forgejo 15.0.4 with the password form hidden: a first run creates, a
  second run is a no-op, and a changed unit or description is patched.

- **Applications no longer have to connect to PostgreSQL as the cluster
  superuser.** `portablevps.postgres.user` names the role the container image
  creates on first boot, and that role is the superuser: it can read every
  database on the box, create roles, bypass row-level security and open a
  replication stream. Backups genuinely need it, since `pg_basebackup` requires
  `REPLICATION` — applications never did, yet pointing them at it was the only
  thing the module offered. New `portablevps.postgres.appRoles.<name>` declares
  an unprivileged login role instead: created and then explicitly held to
  `NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS`, granted
  `CONNECT`/`TEMPORARY` on its one database with `PUBLIC` revoked, and made owner
  of its schema (`public` by default, or a namespace of its own via `schema`) so a
  migration tool can still create and alter its own tables. The superuser stays
  for administration and for the backup chain.

  Roles are reconciled on every activation rather than seeded into
  `/docker-entrypoint-initdb.d`, because an init script only ever runs on an empty
  cluster: a rotated password, or a host rebuilt by `restore.sh` from a physical
  backup, would otherwise never converge. The password is read from its secret
  file at activation and reaches `psql` through the environment (`\getenv`), so it
  appears in neither the process list nor the world-readable store — the new
  `postgres-app-roles` check asserts that, alongside every privilege clause.
  Prototype/local-VM hosts fall back to a fixed password file, so
  disaster-recovery runs still need no sops.

  Assertions catch the two ways this goes wrong quietly: naming an app role after
  the superuser, and pointing one at a database the cluster never creates.

- **The dead-man's switch now also goes quiet when alerts can't be
  delivered, not only when the pipeline is down.** An Alertmanager whose
  receiver rejects every send still answers `/-/healthy`. So when an SMTP relay
  started refusing the monitoring box (`525 5.7.1 Unauthorized IP address`),
  every alert email was lost for six days while the pulse kept reporting all
  well. The pulse is now also withheld while Alertmanager's self-scraped
  `alertmanager_notifications_failed_total` rose within
  `deadMansSwitch.notificationFailureWindow` (default `30m`; `null` disables).
  The external monitor is then the one channel left that can say so. The
  check fails closed: an unanswerable query withholds too. Replayed against
  the real outage, the query is empty before and after it and non-empty
  throughout, so the external alarm would have fired within minutes of the
  first failed notification.
- **New log alert `AuthentikEmailSendFailing`** (`rules-vlogs/authentik.yml`):
  any authentik `send_mail` attempt that ended with an exception in the last
  15 minutes. A failed signup confirmation leaves the enrollee with an
  inactive account and no email, and nothing else surfaces it. Validated with
  `vmalert -dryRun` and replayed against real logs: it fires on both failure
  windows of that outage and stays silent on successful sends.

- **Container environment values with spaces now reach the app intact.** The `website` and
  `custom` apps wrote `Environment=KEY=value` unquoted into their Quadlet units, and Quadlet
  (like systemd) splits that line on spaces: `OIDC_SCOPES=openid profile email offline_access`
  arrived as `OIDC_SCOPES=openid`, plus stray `profile`, `email` and `offline_access` variables.
  Every `Environment=` line is now quoted, with `\`, `"` and `%` escaped (`lib/quadlet.nix`), and
  invalid names or values with newlines fail at evaluation. A `quadlet-environment` flake check
  guards the rendering. **Check deployed apps after upgrading:** a value that used to be cut off
  now arrives in full.
- **The installed CLI binary is now `pvps`, not `portablevps`.** `mise use -g
  github:sdegroot/portablevps` and `nix run github:sdegroot/portablevps`
  both now give you a `pvps` command; `nix build .#pvps`/`nix run .#pvps`
  from a checkout too (`.#portablevps` no longer exists). The project,
  repository, Go module path, and NixOS option namespace (`portablevps.*`)
  are unchanged — only the CLI command got shorter.
- **portablevps is now a standalone repository**, extracted from the
  `epistola-nix-infra` monorepo with its own release cycle. The Nix flake
  library and Go CLI live at the repo root (no more `?dir=portablevps`);
  consume it as `github:sdegroot/portablevps`.
- **`portablevps --version` now exists.** Wired through `-ldflags`; the Nix
  build reports a git-revision-derived version, and tagged releases will
  report their real semver tag.
- **Server definitions now catch typos in `placement`/`info` immediately**,
  with a named-option error (and a "did you mean...?" suggestion) instead of
  a confusing failure deep inside unrelated module evaluation later.
- **`service migrate` now verifies the target's TLS certificate before
  touching the source**, aborting the cutover early if one never appears,
  and **automatically repoints internal NetBird DNS** and reports a
  restore-drill metric after a verified migration (previously manual
  follow-up steps only present in the legacy Python CLI).
- **No more Epistola-specific defaults in the tool itself.** The
  `epistola-suite` app (Epistola's own product, not a generically
  self-hostable one) moved to a consumer-side overlay on the generic
  `portablevps.apps.custom` schema; remaining example values and comments
  referencing `epistola.*` domains were genericized.
- **Fixed a false "registered backup path does not exist" failure during
  `test dr`/`service migrate`** for backup paths that live inside a
  root-only-accessible directory (e.g. Traefik's `acme.json`, under a `700`
  directory). The seed/verify existence checks now run as root (`sudo test
  -d`/`-f`) instead of as the unprivileged admin user, which previously
  couldn't even traverse into the directory to see the file.
- **Fixed `test dr` against a secrets-bearing server**: the restore host,
  never provisioned under the source's identity, could never decrypt the
  source's sops secrets once switched into it (`0 successful groups
  required, got 0`), stranding the restore host mid-switch on failure. `test
  dr` now re-encrypts the source's tracked secrets file to the restore
  host's own already-registered recipient before switching (no private key
  ever leaves the operator's machine) and guarantees a revert on every exit
  path, success or failure. Secrets-bearing drills now require
  `--restore-server` (not `--restore-host`). See `docs/adr/0004-cross-host-
  secrets-for-restore-drills.md`.
