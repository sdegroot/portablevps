# Provides a NetBird-first Traefik proxy for hostname and SNI based routing.
{ config, lib, pkgs, ... }:

let
  cfg = config.portablevps.proxy;
  # Traefik 3.7.18 fixes GHSA-cp28-5662-543f: sanitizePath left path-parameter
  # dot-segments (`/api/..;x/admin`) in place, so a backend that resolves them
  # could be reached past a deniedPathPrefixes rule. It also fixes three more
  # high advisories (GHSA-x5pf-cqh3-2gv8, GHSA-p956-6gvv-mxqp,
  # GHSA-ccgh-9g52-6vwg). nixos-26.05 still ships 3.7.16, and a source build of
  # a newer one is not in the binary cache, so every host would compile it.
  # Use upstream's static release binary instead (CGO off, no dynamic
  # linking), pinned by the hashes in its traefik_v<version>_checksums.txt.
  # The version check retires this by itself once nixpkgs catches up.
  # 3.7.21 fixes four more high advisories (GHSA-h422-c34x-hh7w,
  # GHSA-m3gr-xf9r-m4pm, GHSA-mr26-95m4-7g93, GHSA-wggr-xpvg-397w: mTLS options,
  # unreadable CA files, WASM plugins, Kubernetes), none of which this module
  # uses. 3.7.22 logs a warning for every TLS option that still allows
  # non-post-quantum key exchanges, the default one included: noise, not an
  # error.
  traefikUpstreamVersion = "3.7.22";
  traefikUpstreamBinaries = {
    x86_64-linux = { arch = "amd64"; hash = "sha256-8V3vsUL7Xy5dQSmULcnv4BpAfcxfZEafepH0c+0k4vI="; };
    aarch64-linux = { arch = "arm64"; hash = "sha256-ijoZ2KKdpZELRVcVd/p2a/Y8ryGVD117GXPKmZZkbTE="; };
  };
  traefikUpstream =
    let bin = traefikUpstreamBinaries.${pkgs.stdenv.hostPlatform.system};
    in pkgs.stdenvNoCC.mkDerivation {
      pname = "traefik";
      version = traefikUpstreamVersion;
      src = pkgs.fetchurl {
        url = "https://github.com/traefik/traefik/releases/download/v${traefikUpstreamVersion}/traefik_v${traefikUpstreamVersion}_linux_${bin.arch}.tar.gz";
        inherit (bin) hash;
      };
      sourceRoot = ".";
      dontConfigure = true;
      dontBuild = true;
      installPhase = ''
        runHook preInstall
        install -Dm755 traefik $out/bin/traefik
        runHook postInstall
      '';
      meta = pkgs.traefik.meta // {
        mainProgram = "traefik";
        sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      };
    };
  traefikPackage =
    if lib.versionAtLeast pkgs.traefik.version traefikUpstreamVersion
      || !(traefikUpstreamBinaries ? ${pkgs.stdenv.hostPlatform.system})
    then pkgs.traefik
    else traefikUpstream;
  netbirdEnabled = config.portablevps.network.enable or false;
  # This is a NetBird-first proxy: its internal routes bind the mesh interface
  # and ACME uses the operator's DNS. Where there is no mesh (a local VM), it
  # goes inert — the server keeps its proxy config, but no Traefik is built.
  # (The proxy follows the mesh, not the secrets mode.)
  proxyInert = !netbirdEnabled;
  netbirdName = config.portablevps.network.name or config.networking.hostName;
  netbirdInterface = config.portablevps.network.interface;
  stagingCaServer = "https://acme-staging-v02.api.letsencrypt.org/directory";
  acmeResolverName =
    if cfg.acme.resolverName != null
    then cfg.acme.resolverName
    else "dns01-${cfg.acme.environment}";
  acmeCaServer =
    if cfg.acme.caServer != null
    then cfg.acme.caServer
    else if cfg.acme.environment == "staging"
    then stagingCaServer
    else "";
  # True when any meaningful proxy sub-option is set. Used to fail evaluation
  # when a server configures the proxy but forgets portablevps.proxy.enable = true,
  # which would otherwise leave Traefik and ACME silently inert.
  proxyConfigured =
    cfg.testBackend.enable
    || cfg.http.services != { }
    || cfg.tcp.services != { }
    || cfg.acme.email != ""
    || cfg.acme.dnsProvider != ""
    || cfg.dns.managedZones != [ ]
    || cfg.dns.acmeDelegatedZone != null;
  visibilityType = lib.types.enum [ "internal" "netbird-edge" "direct-public" ];

  httpServiceType = lib.types.submodule {
    options = {
      domain = lib.mkOption {
        type = lib.types.str;
        description = "Primary DNS name routed to this HTTP service.";
      };

      aliases = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Additional DNS names routed to this HTTP service.";
      };

      upstream = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Single HTTP upstream URL, for example http://127.0.0.1:3000. Set
          exactly one of `upstream` or `upstreams`.
        '';
      };

      upstreams = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "http://127.0.0.1:4322" "http://127.0.0.1:4323" ];
        description = ''
          Multiple HTTP upstream URLs load-balanced by Traefik. Combined with
          `healthCheck`, Traefik routes only to healthy backends — this is how a
          blue-green app exposes both colour ports while only the running one
          receives traffic. Set exactly one of `upstream` or `upstreams`.
        '';
      };

      healthCheck = lib.mkOption {
        type = lib.types.nullOr (lib.types.submodule {
          options = {
            path = lib.mkOption {
              type = lib.types.str;
              default = "/";
              description = "HTTP path Traefik probes to decide a backend is healthy.";
            };
            interval = lib.mkOption {
              type = lib.types.str;
              default = "3s";
              description = "How often Traefik probes each backend.";
            };
            timeout = lib.mkOption {
              type = lib.types.str;
              default = "2s";
              description = "Per-probe timeout.";
            };
          };
        });
        default = null;
        description = ''
          Optional Traefik active health check for the load balancer. Required in
          practice when `upstreams` lists more than one backend so Traefik only
          dispatches to backends that are up (e.g. blue-green colour ports).
        '';
      };

      maintenance = {
        enable = lib.mkEnableOption "a planned-maintenance response for this HTTP service";

        serviceName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Customer portal";
          description = ''
            Human-readable service name shown on the maintenance page. Defaults
            to the service's primary domain.
          '';
        };
      };

      visibility = lib.mkOption {
        type = visibilityType;
        default = "internal";
        description = "Ingress path: internal (mesh-only), netbird-edge (public via the mesh edge), or direct-public.";
      };

      extraRouterConfig = lib.mkOption {
        type = lib.types.attrs;
        default = { };
        description = "Extra Traefik HTTP router configuration.";
      };

      deniedPathPrefixes = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "/admin" "/api/v1/admin" ];
        description = ''
          Path prefixes shadowed by a higher-priority router that uses
          Traefik's noop internal service. This is intended for public routes
          that should expose the same backend with selected surfaces hidden.
        '';
      };

      deniedPathExceptions = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "/api/v3/flows/executor/" "/api/v3/core/users/me/" ];
        description = ''
          Path prefixes inside `deniedPathPrefixes` that stay reachable. This
          turns a denied prefix into an allowlist: deny `/api/` and except the
          few API paths the public pages use. Has no effect without
          `deniedPathPrefixes`.
        '';
      };
    };
  };

  tcpServiceType = lib.types.submodule {
    options = {
      domain = lib.mkOption {
        type = lib.types.str;
        description = "SNI name routed to this TCP service.";
      };

      targetHost = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "TCP upstream host.";
      };

      targetPort = lib.mkOption {
        type = lib.types.port;
        description = "TCP upstream port.";
      };

      tlsPassthrough = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Pass TLS through to the upstream service.";
      };

      proxyProtocol = lib.mkOption {
        type = lib.types.nullOr (lib.types.enum [ 1 2 ]);
        default = null;
        example = 2;
        description = ''
          Send a PROXY protocol header of this version to the upstream, so it
          learns the real client address instead of this proxy's. Only for an
          upstream that expects it from this host, such as a backend's
          `portablevps.proxy.edgeEntryPoint` that lists this host in its
          `trustedIPs`. Any other upstream fails the TLS handshake.
        '';
      };

      visibility = lib.mkOption {
        type = visibilityType;
        default = "internal";
        description = "Ingress path: internal (mesh-only), netbird-edge (public via the mesh edge), or direct-public.";
      };
    };
  };

  # Public routes are the ones reachable from outside the mesh, so they are the
  # only ones attached to the edge entry point.
  isPublicVisibility = visibility: visibility != "internal";
  routerEntryPoints = service:
    [ cfg.entryPointName ]
    ++ lib.optional (cfg.edgeEntryPoint.enable && isPublicVisibility service.visibility) cfg.edgeEntryPoint.name;

  hostRule = names:
    lib.concatStringsSep " || " (map (name: "Host(`${name}`)") names);

  hostSniRule = domain: "HostSNI(`${domain}`)";

  pathPrefixRule = prefixes:
    lib.concatStringsSep " || " (map (prefix: "PathPrefix(`${prefix}`)") prefixes);

  testHttpServices = lib.optionalAttrs cfg.testBackend.enable {
    proxy-test = {
      domain = cfg.testBackend.domain;
      aliases = [ ];
      upstream = "http://127.0.0.1:${toString cfg.testBackend.port}";
      visibility = cfg.testBackend.visibility;
      extraRouterConfig = { };
    };
  };

  httpServicesConfig = cfg.http.services // testHttpServices;
  serviceInMaintenance = service: service.maintenance.enable or false;
  maintenanceServices = lib.filterAttrs
    (_name: service: serviceInMaintenance service)
    httpServicesConfig;
  hasMaintenanceServices = maintenanceServices != { };
  maintenanceUpstream = "http://127.0.0.1:${toString cfg.maintenanceBackendPort}";
  # A service points at either one `upstream` or a list of `upstreams`; resolve
  # to a canonical non-empty list, and a single representative URL for the
  # (single-target) NetBird DNS plan.
  serviceUpstreams = service:
    if serviceInMaintenance service then [ maintenanceUpstream ]
    else if service.upstreams or [ ] != [ ] then service.upstreams
    else lib.optional (service.upstream or null != null) service.upstream;
  serviceUpstream = service: lib.head (serviceUpstreams service);
  normalizeDnsName = name:
    if lib.hasSuffix "." name then name else "${name}.";
  normalizeDomain = name:
    lib.removeSuffix "." name;
  normalizePublicTarget = target:
    if cfg.dns.publicRecordType == "CNAME" then normalizeDnsName target else target;
  acmeChallengeName = domain: "_acme-challenge.${domain}.";
  domainIsInZone = domain: zone:
    let
      normalizedDomain = normalizeDomain domain;
      normalizedZone = normalizeDomain zone;
    in
    normalizedDomain == normalizedZone || lib.hasSuffix ".${normalizedZone}" normalizedDomain;
  managedAcmeZoneFor = domain:
    lib.findFirst (zone: domainIsInZone domain zone) null cfg.dns.managedZones;
  acmeChallengeTarget = domain:
    if managedAcmeZoneFor domain != null
    then null
    else if cfg.dns.acmeDelegatedZone == null
    then null
    else "_acme-challenge.${domain}.${normalizeDnsName cfg.dns.acmeDelegatedZone}";
  netbirdDnsTarget =
    if cfg.dns.netbirdCnameTarget != null
    then normalizeDnsName cfg.dns.netbirdCnameTarget
    else normalizeDnsName netbirdName;
  publicDnsTarget =
    if cfg.dns.publicTarget != null
    then normalizePublicTarget cfg.dns.publicTarget
    else null;

  hstsMiddlewareName = "portablevps-hsts";
  serviceGetsHsts = service: cfg.hsts.enable && isPublicVisibility service.visibility;

  httpRouters = lib.mapAttrs
    (name: service:
      let
        # A health-checked (multi-backend) service gets a retry middleware: when a
        # backend is drained mid-deploy (blue-green flip), a request dispatched to
        # it before the health check catches up gets connection-refused; retry
        # re-dispatches to the healthy backend so the flip is truly zero-downtime.
        retryMiddlewares = lib.optional
          (service.healthCheck or null != null && !serviceInMaintenance service)
          "${name}-retry";
        hstsMiddlewares = lib.optional (serviceGetsHsts service) hstsMiddlewareName;
        # extraRouterConfig.middlewares is appended, not substituted, so a
        # service's own middlewares never silently drop retry or HSTS.
        middlewares = retryMiddlewares ++ hstsMiddlewares
          ++ (service.extraRouterConfig.middlewares or [ ]);
      in
      {
        rule = hostRule ([ service.domain ] ++ service.aliases);
        entryPoints = routerEntryPoints service;
        service = name;
        tls = {
          options = "default";
        } // lib.optionalAttrs cfg.acme.enable {
          certResolver = acmeResolverName;
        };
      }
      // lib.optionalAttrs (middlewares != [ ]) { inherit middlewares; }
      // builtins.removeAttrs service.extraRouterConfig [ "middlewares" ])
    httpServicesConfig;

  httpMiddlewares = lib.listToAttrs (lib.concatLists (lib.mapAttrsToList
    (name: service:
      lib.optional (service.healthCheck or null != null && !serviceInMaintenance service) {
        name = "${name}-retry";
        value.retry = { attempts = 2; initialInterval = "100ms"; };
      })
    httpServicesConfig))
  // lib.optionalAttrs (lib.any serviceGetsHsts (lib.attrValues httpServicesConfig)) {
    ${hstsMiddlewareName}.headers = {
      stsSeconds = cfg.hsts.maxAge;
      stsIncludeSubdomains = cfg.hsts.includeSubDomains;
      stsPreload = cfg.hsts.preload;
    };
  };

  httpDenyRouters = lib.listToAttrs (lib.flatten (lib.mapAttrsToList
    (name: service:
      lib.optional ((service.deniedPathPrefixes or [ ]) != [ ]) {
        name = "${name}-denied-paths";
        value = {
          rule = "(${hostRule ([ service.domain ] ++ service.aliases)}) && (${pathPrefixRule (service.deniedPathPrefixes or [ ])})"
            + lib.optionalString ((service.deniedPathExceptions or [ ]) != [ ])
              " && !(${pathPrefixRule service.deniedPathExceptions})";
          entryPoints = routerEntryPoints service;
          service = "noop@internal";
          priority = 10000;
          tls = {
            options = "default";
          } // lib.optionalAttrs cfg.acme.enable {
            certResolver = acmeResolverName;
          };
        };
      })
    httpServicesConfig));

  httpServices = lib.mapAttrs
    (_name: service: {
      loadBalancer = {
        servers = map (url: { inherit url; }) (serviceUpstreams service);
      } // lib.optionalAttrs (service.healthCheck or null != null && !serviceInMaintenance service) {
        healthCheck = {
          inherit (service.healthCheck) path interval timeout;
        };
      };
    })
    httpServicesConfig;

  tcpRouters = lib.mapAttrs
    (name: service: {
      rule = hostSniRule service.domain;
      entryPoints = [ cfg.entryPointName ];
      service = name;
      tls.passthrough = service.tlsPassthrough;
    } // lib.optionalAttrs (cfg.tcp.maxConnectionsPerIP != null) {
      middlewares = [ "per-ip-connections" ];
    })
    cfg.tcp.services;

  proxyProtocolTransport = version: "proxy-protocol-v${toString version}";
  tcpProxyProtocolVersions = lib.unique (lib.filter (v: v != null)
    (map (service: service.proxyProtocol) (lib.attrValues cfg.tcp.services)));

  tcpServices = lib.mapAttrs
    (_name: service: {
      loadBalancer = {
        servers = [
          { address = "${service.targetHost}:${toString service.targetPort}"; }
        ];
      } // lib.optionalAttrs (service.proxyProtocol != null) {
        serversTransport = proxyProtocolTransport service.proxyProtocol;
      };
    })
    cfg.tcp.services;

  hasRoutes = httpServicesConfig != { } || cfg.tcp.services != { };
  httpDomainEntries = lib.flatten (lib.mapAttrsToList
    (serviceName: service:
      map
        (domain: {
          inherit domain serviceName;
          routeType = "http";
          visibility = service.visibility;
          upstream = serviceUpstream service;
        })
        ([ service.domain ] ++ service.aliases))
    httpServicesConfig);
  tcpDomainEntries = lib.mapAttrsToList
    (serviceName: service: {
      domain = service.domain;
      inherit serviceName;
      routeType = "tcp";
      visibility = service.visibility;
      upstream = "${service.targetHost}:${toString service.targetPort}";
    })
    cfg.tcp.services;
  domainEntries = httpDomainEntries ++ tcpDomainEntries;
  hasDirectPublicRoutes = lib.any (entry: entry.visibility == "direct-public") domainEntries;
  hasNonDirectPublicRoutes = lib.any (entry: entry.visibility != "direct-public") domainEntries;
  domainPlanEntries = map
    (entry: entry // {
      acme = lib.optionalAttrs cfg.acme.enable {
        challenge = acmeChallengeName entry.domain;
        mode =
          if managedAcmeZoneFor entry.domain != null
          then "managed-zone"
          else "cname-delegation";
        managedZone = managedAcmeZoneFor entry.domain;
        target = acmeChallengeTarget entry.domain;
        resolver = acmeResolverName;
      };
      dns = {
        public = if (entry.visibility == "netbird-edge" || entry.visibility == "direct-public") && publicDnsTarget != null then {
          type = cfg.dns.publicRecordType;
          name = normalizeDnsName entry.domain;
          target = publicDnsTarget;
          purpose =
            if entry.visibility == "netbird-edge"
            then "Public clients enter through the NetBird reverse proxy edge."
            else "Public clients connect directly to the VPS public ingress target.";
        } else null;
        netbird =
          if entry.visibility == "internal" || (entry.visibility == "netbird-edge" && cfg.dns.netbirdEdgeOverrides) then {
            type = "CNAME";
            name = normalizeDnsName entry.domain;
            target = netbirdDnsTarget;
            purpose =
              if entry.visibility == "netbird-edge"
              then "Split-horizon override for connected NetBird clients."
              else "Internal service DNS for connected NetBird clients.";
          } else null;
      };
    })
    domainEntries;
  domainPlan = {
    server = config.networking.hostName;
    netbirdName = netbirdName;
    publicTarget = publicDnsTarget;
    publicRecordType = cfg.dns.publicRecordType;
    netbirdCnameTarget = netbirdDnsTarget;
    acmeDelegatedZone = cfg.dns.acmeDelegatedZone;
    managedZones = cfg.dns.managedZones;
    domains = domainPlanEntries;
  };
  domainPlanFile = pkgs.writeText "portablevps-proxy-domains.json" (builtins.toJSON domainPlan);
  domainPlanCommand = pkgs.writeShellScriptBin "portablevps-proxy-domain-plan" ''
    exec ${pkgs.jq}/bin/jq . ${domainPlanFile}
  '';

  testBackendScript = pkgs.writeText "portablevps-proxy-test-backend.py" ''
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            body = b"portablevps proxy test ok\n"
            self.send_response(200)
            self.send_header("content-type", "text/plain")
            self.send_header("content-length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, fmt, *args):
            return

    HTTPServer(("127.0.0.1", ${toString cfg.testBackend.port}), Handler).serve_forever()
  '';

  escapeHtml = builtins.replaceStrings
    [ "&" "<" ">" ''"'' "'" ]
    [ "&amp;" "&lt;" "&gt;" "&quot;" "&#39;" ];
  maintenancePage = service:
    let
      serviceName =
        if service.maintenance.serviceName or null != null
        then service.maintenance.serviceName
        else service.domain;
    in
    pkgs.writeTextDir "maintenance.html" ''
      <!doctype html>
      <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>Planned maintenance</title>
          <style>
            :root { color-scheme: light dark; font-family: system-ui, sans-serif; }
            body { display: grid; min-height: 100vh; margin: 0; place-items: center; }
            main { max-width: 40rem; padding: 2rem; text-align: center; }
            h1 { margin-bottom: .75rem; }
            p { font-size: 1.125rem; line-height: 1.6; }
          </style>
        </head>
        <body>
          <main>
            <h1>Planned maintenance</h1>
            <p>${escapeHtml serviceName} is currently unavailable due to planned maintenance. Please try again later.</p>
          </main>
        </body>
      </html>
    '';

  testCertificate = pkgs.runCommand "portablevps-proxy-test-certificate"
    { nativeBuildInputs = [ pkgs.openssl ]; }
    ''
      mkdir -p "$out"
      openssl req \
        -x509 \
        -newkey rsa:2048 \
        -nodes \
        -days 30 \
        -subj ${lib.escapeShellArg "/CN=${cfg.testBackend.domain}"} \
        -addext ${lib.escapeShellArg "subjectAltName = DNS:${cfg.testBackend.domain}"} \
        -keyout "$out/key.pem" \
        -out "$out/cert.pem"
    '';
in
{
  imports = [ ./network.nix ];

  options.portablevps.proxy = {
    enable = lib.mkEnableOption "NetBird-first Traefik proxy";

    entryPointName = lib.mkOption {
      type = lib.types.str;
      default = "websecure";
      description = "Traefik entry point used for application HTTPS traffic.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 443;
      description = "Local HTTPS/TLS port served by Traefik.";
    };

    openPublicFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open the proxy port on the public host firewall.";
    };

    hsts = {
      enable = lib.mkEnableOption ''
        a Strict-Transport-Security header on every public HTTP route
        (visibility netbird-edge or direct-public). Browsers then refuse plain
        HTTP for the name for `maxAge` seconds, so an attacker on the path
        cannot downgrade a returning visitor. A value the app sets itself is
        overwritten'';

      maxAge = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 31536000;
        description = "max-age in seconds (default one year). Set 0 to make browsers forget it.";
      };

      includeSubDomains = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Also cover every subdomain of each public name. Only when every one of
          them serves HTTPS: browsers will refuse plain HTTP for all of them.
        '';
      };

      preload = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Add the `preload` token. Submitting a domain to the browsers' preload
          list is close to permanent; leave this off unless you mean to.
        '';
      };
    };

    edgeEntryPoint = {
      enable = lib.mkEnableOption ''
        a second TLS entry point for traffic forwarded by a layer-4 edge proxy.
        It carries only the public routes (visibility netbird-edge or
        direct-public), so an internal route cannot be reached through the
        edge by pairing a public SNI with an internal Host header. It reads the
        PROXY protocol from `trustedIPs`, so the routes see the real client
        address instead of the edge's. The port opens on the mesh interface
        only; restrict who may reach it in the mesh ACL'';

      name = lib.mkOption {
        type = lib.types.str;
        default = "websecure-edge";
        description = "Traefik entry point name for edge-forwarded traffic.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 8443;
        description = "Port of the edge entry point, opened on the mesh interface.";
      };

      trustedIPs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "100.85.147.152/32" ];
        description = ''
          Mesh addresses of the edge proxies whose PROXY protocol header is
          believed. A connection from anywhere else is read without one, so an
          edge that sends the header from an address missing here fails every
          TLS handshake. When the edge is rebuilt and gets a new mesh address,
          update this first.
        '';
      };
    };

    maintenanceBackendPort = lib.mkOption {
      type = lib.types.port;
      default = 18081;
      description = "Loopback port for the proxy's planned-maintenance HTTP backend.";
    };

    metrics = {
      enable = lib.mkEnableOption ''
        a loopback Prometheus metrics endpoint on Traefik. It binds 127.0.0.1 only
        and is meant to be scraped by this host's own OpenTelemetry collector (see
        modules/system/telemetry.nix), which stamps the fleet host.name/service.*
        resource attributes and ships the series to the monitoring gateway — so
        Traefik metrics land per-host like every other metric'';
      port = lib.mkOption {
        type = lib.types.port;
        default = 8082;
        description = "Loopback port for Traefik's Prometheus metrics endpoint (bound to 127.0.0.1).";
      };
      entryPointName = lib.mkOption {
        type = lib.types.str;
        default = "metrics";
        description = "Traefik entry point name dedicated to the Prometheus metrics endpoint.";
      };
    };

    acme = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable ACME DNS-01 certificate issuance.";
      };

      email = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "ACME account email used by Traefik.";
      };

      dnsProvider = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Traefik/lego DNS provider name used for DNS-01 validation.";
      };

      environmentFile = lib.mkOption {
        type = lib.types.str;
        default = "/etc/portablevps/traefik-acme.env";
        description = "Environment file containing DNS provider credentials for Traefik ACME.";
      };

      environment = lib.mkOption {
        type = lib.types.enum [ "production" "staging" ];
        default = "production";
        description = "ACME issuance environment. Staging uses Let's Encrypt staging and a separate resolver name.";
      };

      caServer = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional ACME CA directory URL override. Defaults to Let's Encrypt staging only when portablevps.proxy.acme.environment is staging.";
      };

      resolverName = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional Traefik certificate resolver name override. Defaults to dns01-production or dns01-staging.";
      };

      propagationDelayBeforeChecks = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Seconds Traefik waits before checking DNS-01 TXT propagation.";
      };

      dnsResolvers = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "9.9.9.9:53" "1.1.1.1:53" ];
        description = ''
          Nameservers lego uses for ACME DNS-01 zone discovery and propagation
          checks. Defaults to public resolvers so the challenge is resolved
          against public authoritative DNS, not the host's system resolver.
          Essential on hosts where NetBird split-DNS routes the managed zone
          (e.g. int.example.com) to the mesh resolver: that resolver only knows
          peer names and returns REFUSED for `_acme-challenge` lookups, which
          otherwise fails issuance ("could not find zone"). Set to [] to use the
          system resolver.
        '';
      };
    };

    dns = {
      acmeDelegatedZone = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "acme.portablevps.io";
        description = "Delegated DNS zone that receives ACME DNS-01 TXT records.";
      };

      managedZones = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "int.portablevps.io" ];
        description = "DNS zones delegated to the ACME provider where Traefik can create challenge TXT records directly.";
      };

      publicTarget = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "eu1.netbird.services.";
        description = "Public DNS target for services marked visibility = netbird-edge or direct-public.";
      };

      publicRecordType = lib.mkOption {
        type = lib.types.enum [ "CNAME" "A" "AAAA" ];
        default = "CNAME";
        description = "DNS record type used for generated public DNS records.";
      };

      netbirdCnameTarget = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "test-vps.portablevps.int.";
        description = "Private NetBird DNS CNAME target. Defaults to the configured NetBird peer name.";
      };

      netbirdEdgeOverrides = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Also emit NetBird private DNS records for services marked
          visibility = "netbird-edge". This supports split-horizon DNS where
          public clients enter through the NetBird reverse proxy edge, while
          connected NetBird clients resolve the same canonical hostname directly
          to the serving peer.
        '';
      };
    };

    http.services = lib.mkOption {
      type = lib.types.attrsOf httpServiceType;
      default = { };
      description = "HTTP services routed by hostname.";
    };

    tcp.services = lib.mkOption {
      type = lib.types.attrsOf tcpServiceType;
      default = { };
      description = "TCP services routed by SNI.";
    };

    tcp.maxConnectionsPerIP = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      example = 256;
      description = ''
        Cap on simultaneous connections from one client address on each TCP
        route (Traefik's inFlightConn). Further connections are closed until
        one ends. Mind clients behind one NAT (offices, mobile carriers) when
        choosing it. null leaves connections unlimited.
      '';
    };

    tcp.autoBlock = {
      enable = lib.mkEnableOption ''
        automatic blocking of abusive client addresses on a public TCP edge.
        Two layers: a kernel limit on how fast one address may open new
        connections to the proxy port (iptables hashlimit; excess SYNs are
        dropped), and fail2ban jails that ban an address for a while when it
        keeps hitting tcp.maxConnectionsPerIP or opens far more connections
        than any normal client. Bans use the host's fail2ban settings (ban
        time, increments for repeat offenders). The flood jail counts
        Traefik's DEBUG "Handling TCP connection" lines, so it only works with
        Traefik logging at DEBUG in JSON'';

      newConnectionsPerSecond = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = 50;
        description = ''
          New connections per second one address may open to the proxy port
          before further SYNs are dropped (sustained rate). null leaves only
          the fail2ban jails.
        '';
      };

      newConnectionsBurst = lib.mkOption {
        type = lib.types.ints.positive;
        default = 200;
        description = "Burst of new connections allowed above newConnectionsPerSecond before dropping starts.";
      };

      limitHits = {
        maxretry = lib.mkOption {
          type = lib.types.ints.positive;
          default = 10;
          description = "Rejections by tcp.maxConnectionsPerIP within findtime that get an address banned.";
        };
        findtime = lib.mkOption {
          type = lib.types.str;
          default = "10m";
          description = "Window for limitHits.maxretry.";
        };
      };

      flood = {
        maxretry = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1500;
          description = ''
            Connections from one address within findtime that get it banned.
            Set it well above the busiest legitimate client: a crawler, or an
            office behind one address.
          '';
        };
        findtime = lib.mkOption {
          type = lib.types.str;
          default = "5m";
          description = "Window for flood.maxretry.";
        };
      };

      ignoreAddresses = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "100.64.0.0/10" ];
        description = ''
          Addresses these jails never ban. The default is NetBird's address
          range, so mesh peers (operators, the fleet) are never locked out by
          them. The host's other jails (sshd) are not affected.
        '';
      };
    };

    testBackend = {
      enable = lib.mkEnableOption "local proxy smoke-test HTTP backend";

      domain = lib.mkOption {
        type = lib.types.str;
        default = "proxy-test.portablevps.int";
        description = "Hostname routed to the local proxy smoke-test backend.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 18080;
        description = "Loopback port for the local proxy smoke-test backend.";
      };

      visibility = lib.mkOption {
        type = visibilityType;
        default = "internal";
        description = "Ingress path for the proxy smoke-test backend.";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = proxyInert || cfg.enable || !proxyConfigured;
          message = "portablevps.proxy options are configured but portablevps.proxy.enable is false. Set portablevps.proxy.enable = true or remove the proxy configuration.";
        }
      ];
    }

    (lib.mkIf (cfg.enable && !proxyInert) (lib.mkMerge [
    {
      assertions = [
        {
          assertion = !cfg.acme.enable || cfg.acme.email != "";
          message = "portablevps.proxy.acme.email is required when portablevps.proxy.enable is true.";
        }
        {
          assertion = !cfg.acme.enable || cfg.acme.dnsProvider != "";
          message = "portablevps.proxy.acme.dnsProvider is required when portablevps.proxy.enable is true.";
        }
        {
          assertion = lib.all (service: service.tlsPassthrough) (lib.attrValues cfg.tcp.services);
          message = "portablevps.proxy.tcp.services currently supports only tlsPassthrough = true.";
        }
        {
          assertion = lib.all
            (service: (service.upstream != null) != (service.upstreams != [ ]))
            (lib.attrValues cfg.http.services);
          message = "portablevps.proxy.http.services.<name>: set exactly one of `upstream` (single) or `upstreams` (list).";
        }
        {
          assertion = !hasDirectPublicRoutes || cfg.openPublicFirewall;
          message = "portablevps.proxy.openPublicFirewall must be true when any proxy route has visibility = \"direct-public\".";
        }
        {
          assertion = !cfg.openPublicFirewall || !hasNonDirectPublicRoutes;
          message = "portablevps.proxy.openPublicFirewall can only be true when all proxy routes have visibility = \"direct-public\".";
        }
        {
          assertion = !cfg.edgeEntryPoint.enable || cfg.edgeEntryPoint.trustedIPs != [ ];
          message = "portablevps.proxy.edgeEntryPoint.trustedIPs must list the edge proxies' mesh addresses.";
        }
        {
          assertion = !cfg.edgeEntryPoint.enable || cfg.edgeEntryPoint.port != cfg.port;
          message = "portablevps.proxy.edgeEntryPoint.port must differ from portablevps.proxy.port.";
        }
        {
          assertion = !cfg.edgeEntryPoint.enable || !cfg.openPublicFirewall;
          message = "portablevps.proxy.edgeEntryPoint is for a backend behind an edge; a host with openPublicFirewall is the edge itself.";
        }
      ];

      services.traefik = {
        enable = true;
        package = lib.mkDefault traefikPackage;
        environmentFiles = lib.optional cfg.acme.enable cfg.acme.environmentFile;
        staticConfigOptions = lib.mkMerge [
          {
            entryPoints.${cfg.entryPointName}.address = ":${toString cfg.port}";
          }
          (lib.mkIf cfg.edgeEntryPoint.enable {
            entryPoints.${cfg.edgeEntryPoint.name} = {
              address = ":${toString cfg.edgeEntryPoint.port}";
              proxyProtocol.trustedIPs = cfg.edgeEntryPoint.trustedIPs;
            };
          })
          (lib.mkIf cfg.metrics.enable {
            # Loopback-only Prometheus endpoint; per-router/service/entrypoint
            # labels (incl. `code`) so 5xx ratios and per-service latency are
            # computable. Scraped locally by the host's OTel collector.
            entryPoints.${cfg.metrics.entryPointName}.address = "127.0.0.1:${toString cfg.metrics.port}";
            metrics.prometheus = {
              entryPoint = cfg.metrics.entryPointName;
              addRoutersLabels = true;
              addServicesLabels = true;
              addEntryPointsLabels = true;
            };
          })
          (lib.mkIf cfg.acme.enable {
            certificatesResolvers.${acmeResolverName}.acme = {
              email = cfg.acme.email;
              storage = "${config.services.traefik.dataDir}/acme.json";
              dnsChallenge = {
                provider = cfg.acme.dnsProvider;
              } // lib.optionalAttrs (cfg.acme.propagationDelayBeforeChecks > 0) {
                propagation.delayBeforeChecks = cfg.acme.propagationDelayBeforeChecks;
              } // lib.optionalAttrs (cfg.acme.dnsResolvers != [ ]) {
                resolvers = cfg.acme.dnsResolvers;
              };
            } // lib.optionalAttrs (acmeCaServer != "") {
              caServer = acmeCaServer;
            };
          })
        ];
        dynamicConfigOptions = lib.mkIf hasRoutes {
          http = lib.mkIf (httpServicesConfig != { }) ({
            routers = httpRouters // httpDenyRouters;
            services = httpServices;
          } // lib.optionalAttrs (httpMiddlewares != { }) {
            middlewares = httpMiddlewares;
          });
          tcp = lib.mkIf (cfg.tcp.services != { }) ({
            routers = tcpRouters;
            services = tcpServices;
          } // lib.optionalAttrs (tcpProxyProtocolVersions != [ ]) {
            serversTransports = lib.listToAttrs (map
              (version: lib.nameValuePair (proxyProtocolTransport version) {
                proxyProtocol.version = version;
              })
              tcpProxyProtocolVersions);
          } // lib.optionalAttrs (cfg.tcp.maxConnectionsPerIP != null) {
            middlewares.per-ip-connections.inFlightConn.amount = cfg.tcp.maxConnectionsPerIP;
          });
          tls = lib.mkIf (!cfg.acme.enable && cfg.testBackend.enable) {
            stores.default.defaultCertificate = {
              certFile = "${testCertificate}/cert.pem";
              keyFile = "${testCertificate}/key.pem";
            };
          };
        };
      };

      environment.etc."portablevps/proxy-domains.json".source = domainPlanFile;
      environment.systemPackages = [ domainPlanCommand ];

      services.nginx = lib.mkIf hasMaintenanceServices {
        enable = true;
        virtualHosts = lib.mapAttrs'
          (name: service:
            lib.nameValuePair "portablevps-maintenance-${name}" {
              serverName = service.domain;
              serverAliases = service.aliases;
              listen = [{
                addr = "127.0.0.1";
                port = cfg.maintenanceBackendPort;
              }];
              root = maintenancePage service;
              extraConfig = ''
                error_page 503 /maintenance.html;
                add_header Cache-Control "no-store" always;
              '';
              locations = {
                "/".extraConfig = "return 503;";
                "= /maintenance.html".extraConfig = "internal;";
              };
            })
          maintenanceServices;
      };

      # ACME certificates are service/proxy state. Backing up acme.json lets a
      # restored or migrated host present the existing certificate immediately,
      # while normal DNS-01 issuance remains responsible for renewal. This rides
      # on top of an existing backup destination: it only registers when the
      # host actually has a restic repository, so enabling the proxy on a
      # disposable, backup-less host (e.g. a monitoring server) does not conscript
      # it into needing backup infrastructure just to serve UI names over TLS.
      portablevps.backups.components."traefik-acme" =
        lib.mkIf (cfg.acme.enable && config.portablevps.backups.restic.repository != "") {
          order = 15;
          paths = [ "${config.services.traefik.dataDir}/acme.json" ];
          clearBeforeRestore = [ "${config.services.traefik.dataDir}/acme.json" ];
        };
    }

    (lib.mkIf (cfg.acme.enable && !config.portablevps.secrets.allowPrototypeDefaults) {
      sops.secrets."traefik/acme-env" = {
        path = cfg.acme.environmentFile;
        owner = "traefik";
        group = "traefik";
        mode = "0400";
      };
    })

    (lib.mkIf (cfg.acme.enable && config.portablevps.secrets.allowPrototypeDefaults) {
      environment.etc."portablevps/traefik-acme.env" = {
        mode = "0400";
        text = ''
          # Prototype placeholder. Configure DNS provider credentials before enabling ACME issuance.
        '';
      };
    })

    (lib.mkIf cfg.testBackend.enable {
      systemd.services.portablevps-proxy-test-backend = {
        description = "portablevps proxy smoke-test backend";
        wantedBy = lib.optional (!config.portablevps.restoreMode) "apps.target";
        partOf = [ "apps.target" ];
        serviceConfig = {
          Type = "simple";
          Restart = "always";
          RestartSec = "5s";
          ExecStart = "${pkgs.python3}/bin/python3 ${testBackendScript}";
        };
      };
    })

    (lib.mkIf (netbirdEnabled && !config.portablevps.restoreMode) {
      networking.firewall.interfaces.${netbirdInterface}.allowedTCPPorts =
        [ cfg.port ] ++ lib.optional cfg.edgeEntryPoint.enable cfg.edgeEntryPoint.port;
    })

    (lib.mkIf cfg.openPublicFirewall {
      networking.firewall.allowedTCPPorts = [ cfg.port ];
    })

    (lib.mkIf cfg.tcp.autoBlock.enable (let
      ab = cfg.tcp.autoBlock;
      port = toString cfg.port;
      # Matches only new connections to the proxy port arriving from outside
      # the mesh; established traffic and mesh peers are never rate limited.
      synRule = action: "ip46tables ${action} -p tcp --dport ${port} ! -i ${netbirdInterface} --syn "
        + "-m hashlimit --hashlimit-name pvps-proxy-syn --hashlimit-mode srcip "
        + "--hashlimit-above ${toString ab.newConnectionsPerSecond}/second --hashlimit-burst ${toString ab.newConnectionsBurst} "
        + "--hashlimit-htable-expire 120000 -j DROP";
      # ignoreip per jail, not globally: the host's other jails (sshd) keep
      # banning mesh sources as before.
      jail = maxretry: findtime: {
        port = port;
        inherit maxretry findtime;
        backend = "systemd";
        journalmatch = "_SYSTEMD_UNIT=traefik.service";
        ignoreip = lib.concatStringsSep " " ([ "127.0.0.1/8" "::1" ] ++ ab.ignoreAddresses);
      };
    in {
      assertions = [
        {
          assertion = config.services.fail2ban.enable;
          message = "portablevps.proxy.tcp.autoBlock needs services.fail2ban.enable (the cloud-vps platform enables it).";
        }
        {
          assertion = cfg.tcp.services != { };
          message = "portablevps.proxy.tcp.autoBlock watches TCP routes; declare portablevps.proxy.tcp.services.";
        }
      ];
      # Traefik's InFlightConnTCP middleware logs, at error level:
      #   {"level":"error",...,"error":"max number of connections reached for <ip>",...,"message":"Connection rejected"}
      services.fail2ban.jails.portablevps-proxy-limit = {
        filter.Definition.failregex = ''"error":"max number of connections reached for \[?<HOST>\]?".*"message":"Connection rejected"'';
        settings = jail ab.limitHits.maxretry ab.limitHits.findtime;
      };
      # Traefik's TCP proxy logs, at debug level, one line per connection:
      #   {"level":"debug","address":"<backend>","remoteAddr":"<ip>:<port>",...,"message":"Handling TCP connection"}
      services.fail2ban.jails.portablevps-proxy-flood = {
        filter.Definition.failregex = ''"remoteAddr":"\[?<HOST>\]?:\d+".*"message":"Handling TCP connection"'';
        settings = jail ab.flood.maxretry ab.flood.findtime;
      };
      networking.firewall.extraCommands = lib.mkIf (ab.newConnectionsPerSecond != null) ''
        ${synRule "-I nixos-fw 1"}
      '';
      networking.firewall.extraStopCommands = lib.mkIf (ab.newConnectionsPerSecond != null) ''
        ${synRule "-D nixos-fw"} 2>/dev/null || true
      '';
    }))

    (lib.mkIf config.portablevps.restoreMode {
      systemd.services.traefik.wantedBy = lib.mkForce [ ];
    })
    ]))
  ];
}
