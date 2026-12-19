# Fleet telemetry shipper: an OpenTelemetry Collector that ships this host's
# metrics + logs to the monitoring server's OTLP gateway over the mesh. Enabled
# per server by setting `portablevps.telemetry.endpoint` to the gateway URL.
#
# Runs the collector NATIVELY (not in a container) so its `journald` receiver can
# read the systemd journal directly via journalctl — no rsyslog, no duplicated
# /var/log/syslog file to grow and rotate. Replaces node_exporter (pull) with
# OTLP push. The dedicated monitoring server does NOT set an endpoint: its own
# gateway scrapes its host directly.
{ lib, config, pkgs, ... }:

let
  cfg = config.portablevps.telemetry;
  enabled = cfg.endpoint != "";
  backupsPresent = (config.portablevps.backups.components or { }) != { };
  immutabilityProbeEnabled =
    config.portablevps.backups.immutability.deleteDenyProbe.enable or false;

  # When the proxy exposes a loopback Prometheus endpoint, scrape it here so its
  # series get the same host.name/service.* resource attributes as everything else
  # this collector ships (a direct Traefik->OTLP export would not carry them).
  proxyMetricsEnabled = config.portablevps.proxy.metrics.enable or false;
  proxyMetricsPort = config.portablevps.proxy.metrics.port or 8082;

  # Prometheus endpoints this host reads on loopback: the proxy's, and those of
  # the applications it runs (cfg.prometheusTargets). Read here and pushed with
  # everything else, so nothing on the mesh scrapes a host.
  scrapeConfigs =
    lib.optional proxyMetricsEnabled {
      job_name = "traefik";
      scrape_interval = cfg.scrapeInterval;
      static_configs = [{ targets = [ "127.0.0.1:${toString proxyMetricsPort}" ]; }];
    }
    ++ lib.mapAttrsToList (name: t: {
      job_name = name;
      scrape_interval = cfg.scrapeInterval;
      metrics_path = t.metricsPath;
      static_configs = [{ targets = [ t.target ]; }];
    }) cfg.prometheusTargets;
  prometheusEnabled = scrapeConfigs != [ ];
  isLoopback = target:
    lib.hasPrefix "127.0.0.1:" target || lib.hasPrefix "[::1]:" target || lib.hasPrefix "localhost:" target;

  # PostgreSQL statistics (modules/services/postgres), scraped as its read-only
  # pg_monitor role. The password reaches the collector through its environment.
  pgMetrics = config.portablevps.postgres.metrics or { };
  postgresMetricsEnabled =
    (config.portablevps.postgres.enable or false) && (pgMetrics.enable or false);

  # Resource attributes stamped on every metric/log. service.name (the
  # application) is added when set so telemetry can be differentiated by app, not
  # just host. host.name comes from the CONFIGURED machine name, not the OS
  # hostname, so a repurposed/renamed box never reports under a stale name.
  resourceAttrs = [
    { key = "host.name"; value = config.networking.hostName; action = "upsert"; }
    { key = "service.namespace"; value = cfg.serviceNamespace; action = "upsert"; }
    { key = "host.id"; from_attribute = "host.name"; action = "upsert"; }
  ] ++ lib.optional (cfg.serviceName != "") {
    key = "service.name"; value = cfg.serviceName; action = "upsert";
  };

  # Best-effort push of a single gauge (value = now) to the gateway, stamping
  # host.name so it lands as a per-host series. Never fails its caller — the
  # backup it reports on has already succeeded.
  reportMetric = pkgs.writeShellScript "portablevps-report-metric" ''
    set -u
    metric="''${1:-}"
    [ -n "$metric" ] || { echo "usage: $0 <metric_name>" >&2; exit 2; }
    now_ns="$(${pkgs.coreutils}/bin/date +%s)000000000"
    ts="$(${pkgs.coreutils}/bin/date +%s)"
    host=${lib.escapeShellArg config.networking.hostName}
    payload='{"resourceMetrics":[{"resource":{"attributes":[{"key":"host.name","value":{"stringValue":"'"$host"'"}},{"key":"service.namespace","value":{"stringValue":"${cfg.serviceNamespace}"}}${lib.optionalString (cfg.serviceName != "") '',{"key":"service.name","value":{"stringValue":"${cfg.serviceName}"}}''}]},"scopeMetrics":[{"metrics":[{"name":"'"$metric"'","gauge":{"dataPoints":[{"timeUnixNano":"'"$now_ns"'","asDouble":'"$ts"'}]}}]}]}]}'
    ${pkgs.curl}/bin/curl -sf --max-time 10 \
      -H 'Content-Type: application/json' \
      --data "$payload" \
      "${cfg.endpoint}/v1/metrics" >/dev/null 2>&1 || true
  '';
in
{
  imports = [ ../networking/network.nix ];

  options.portablevps.telemetry = {
    endpoint = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "http://mon.example.int:4318";
      description = "OTLP/HTTP gateway URL this host ships metrics + logs to. Empty disables the shipper (e.g. on the monitoring server itself, whose gateway scrapes it directly).";
    };

    serviceNamespace = lib.mkOption {
      type = lib.types.str;
      default = "portablevps";
      description = "service.namespace stamped on this host's telemetry (the fleet/domain).";
    };

    serviceName = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "service.name stamped on this host's telemetry — the application it runs (e.g. authentik), so metrics and logs can be differentiated by app in addition to host.name.";
    };

    scrapeInterval = lib.mkOption {
      type = lib.types.str;
      default = "30s";
      description = "hostmetrics / docker_stats collection interval.";
    };

    prometheusTargets = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          target = lib.mkOption {
            type = lib.types.str;
            example = "127.0.0.1:4021";
            description = "host:port of the endpoint, on this host's loopback.";
          };
          metricsPath = lib.mkOption {
            type = lib.types.str;
            default = "/metrics";
            example = "/actuator/prometheus";
            description = "Path of the Prometheus exposition.";
          };
        };
      });
      default = { };
      example = lib.literalExpression ''{ my-app = { target = "127.0.0.1:9100"; metricsPath = "/actuator/prometheus"; }; }'';
      description = ''
        Prometheus endpoints of the applications this host runs, by job name. The collector reads
        each on loopback every scrapeInterval and pushes its series with the rest of this host's
        telemetry, stamped with the same host.name and service.* attributes, so an application's
        metrics need no port on the mesh. Only loopback targets are accepted.
      '';
    };
  };

  config = lib.mkIf enabled {
    assertions = lib.mapAttrsToList (name: t: {
      assertion = isLoopback t.target;
      message = "portablevps.telemetry.prometheusTargets.${name}.target (${t.target}) must be on loopback: 127.0.0.1, [::1] or localhost.";
    }) cfg.prometheusTargets ++ lib.optional (cfg.prometheusTargets ? traefik && proxyMetricsEnabled) {
      assertion = false;
      message = "portablevps.telemetry.prometheusTargets.traefik: the job name traefik is the proxy's own.";
    };

    services.opentelemetry-collector = {
      enable = true;
      # contrib build for the docker_stats + journald receivers.
      package = pkgs.opentelemetry-collector-contrib;
      settings = {
        receivers = {
          hostmetrics = {
            collection_interval = cfg.scrapeInterval;
            scrapers = {
              cpu = { };
              memory = { };
              disk = { };
              filesystem = { };
              load = { };
              network = { };
              processes = { };
            };
          };
          # Per-container metrics via the podman-NATIVE receiver (talks podman's
          # own API), not docker_stats — the docker-compat containerStats format
          # doesn't parse reliably ("Could not parse docker containerStats").
          podman_stats = {
            endpoint = "unix:///run/podman/podman.sock";
            collection_interval = cfg.scrapeInterval;
          };

          # Read the systemd journal directly (journalctl) — no rsyslog / file.
          journald = { };

          # Service unit states over D-Bus, for the SystemdUnitFailed alert. Its
          # per-unit CPU time is left off: nothing reads it, and it is three
          # series per unit.
          systemd = {
            collection_interval = cfg.scrapeInterval;
            metrics."systemd.service.cpu.time".enabled = false;
          };
        } // lib.optionalAttrs prometheusEnabled {
          prometheus.config.scrape_configs = scrapeConfigs;
        } // lib.optionalAttrs postgresMetricsEnabled {
          postgresql = {
            endpoint = "127.0.0.1:5432";
            transport = "tcp";
            username = pgMetrics.internal.role;
            password = "\${env:PORTABLEVPS_PG_MONITOR_PASSWORD}";
            databases = pgMetrics.internal.databases;
            collection_interval = pgMetrics.collectionInterval;
            # Loopback to the container's published port; nothing to verify.
            tls.insecure = true;
            # Off by default upstream; the ones a dashboard needs to answer "is
            # the database healthy". postgresql.database.locks is left off: it
            # is mostly the scraper's own catalog locks, one series per relation.
            metrics = lib.genAttrs [
              "postgresql.blks_hit"
              "postgresql.blks_read"
              "postgresql.deadlocks"
              "postgresql.sequential_scans"
              "postgresql.temp_files"
              "postgresql.tup_deleted"
              "postgresql.tup_fetched"
              "postgresql.tup_inserted"
              "postgresql.tup_returned"
              "postgresql.tup_updated"
            ] (_: { enabled = true; });
          };
        };
        processors = {
          batch = { timeout = "10s"; send_batch_size = 1024; };
          resourcedetection = {
            detectors = [ "system" "env" ];
            system.hostname_sources = [ "os" ];
            override = false;
          };
          resource.attributes = resourceAttrs;
          # The systemd receiver sends a 0/1 point per unit for each of eight
          # states. Only "failed" is alerted on, so the other seven are dropped
          # here: one series per unit instead of eight.
          "filter/systemd-failed-only" = {
            error_mode = "ignore";
            metrics.datapoint = [
              ''metric.name == "systemd.unit.state" and attributes["systemd.unit.active_state"] != "failed"''
            ];
          };
        };
        exporters.otlphttp.endpoint = cfg.endpoint;
        service = {
          telemetry = {
            logs.level = "info";
            # Disable the collector's own :8888 Prometheus self-metrics endpoint —
            # nothing scrapes it, and it otherwise contends for the port.
            metrics.level = "none";
          };
          pipelines = {
            metrics = {
              receivers = [ "hostmetrics" "podman_stats" ]
                ++ lib.optional prometheusEnabled "prometheus"
                ++ lib.optional postgresMetricsEnabled "postgresql";
              processors = [ "batch" "resourcedetection" "resource" ];
              exporters = [ "otlphttp" ];
            };
            "metrics/systemd" = {
              receivers = [ "systemd" ];
              processors = [ "filter/systemd-failed-only" "batch" "resourcedetection" "resource" ];
              exporters = [ "otlphttp" ];
            };
            logs = {
              receivers = [ "journald" ];
              processors = [ "batch" "resourcedetection" "resource" ];
              exporters = [ "otlphttp" ];
            };
          };
        };
      };
    };

    # The collector reads root-owned sources: /proc for host + process metrics,
    # the podman API socket for container stats, and the journal via journalctl.
    # The unit states come from systemd over the D-Bus system socket.
    # Run it as root with journalctl on PATH, and relax the module's default
    # hardening enough to see all processes.
    systemd.services.opentelemetry-collector = {
      path = [ pkgs.systemd ];
      # The metrics password file must exist before the collector reads its
      # environment; PostgreSQL itself may come up later (scrapes just fail
      # until it does).
      requires = lib.optional postgresMetricsEnabled pgMetrics.internal.passwordService;
      after = lib.optional postgresMetricsEnabled pgMetrics.internal.passwordService;
      serviceConfig = {
        EnvironmentFile = lib.mkIf postgresMetricsEnabled [ pgMetrics.internal.envFile ];
        DynamicUser = lib.mkForce false;
        User = lib.mkForce "root";
        Group = lib.mkForce "root";
        ProtectProc = lib.mkForce "default";
        ProcSubset = lib.mkForce "all";
        PrivateUsers = lib.mkForce false;
        PrivateDevices = lib.mkForce false;
      };
    };

    # Push the backup-success metric over OTLP after a successful run (the
    # gateway's freshness/presence alerts watch it).
    systemd.services.portablevps-backup = lib.mkIf backupsPresent {
      serviceConfig.ExecStartPost = "${reportMetric} portablevps_backup_last_success_timestamp_seconds";
    };

    # Weekly maintenance (retention, prune, integrity check) stamps its own
    # success; the gateway's BackupMaintenanceStale and
    # BackupMaintenanceMetricAbsent rules watch it.
    systemd.services.portablevps-backup-maintenance = lib.mkIf backupsPresent {
      serviceConfig.ExecStartPost = "${reportMetric} portablevps_backup_maintenance_timestamp_seconds";
    };

    # A successful restore drill is only stamped by the operator restore flow
    # after it has restored data and verified the marker on the rebuilt host.
    # The gateway's RestoreDrillStale rule watches this metric.
    systemd.services.portablevps-backup-restore-drill-report = {
      description = "Report a successful backup restore drill to the telemetry gateway";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${reportMetric} portablevps_backup_restore_drill_timestamp_seconds";
      };
    };

    systemd.services.portablevps-backup-immutability-probe =
      lib.mkIf immutabilityProbeEnabled {
        serviceConfig.ExecStartPost =
          "${reportMetric} portablevps_backup_immutability_probe_timestamp_seconds";
      };

    # Publish deploy outcomes so failures are noticed. ANY system deploy — the
    # unattended pull (system.autoUpgrade / nixos-upgrade) OR an operator
    # cloud:deploy — reports success or failure through these two units, which
    # stamp a host_name-labelled timestamp on the gateway. The gateway's
    # DeployFailing rule fires when a host's most recent deploy failed. journald
    # carries the reason. (Reusable units so any caller can report — the operator
    # deploy triggers them over SSH; see scripts/cloud.py.)
    systemd.services.portablevps-deploy-report-success = {
      description = "Report a successful system deploy to the telemetry gateway";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${reportMetric} portablevps_deploy_last_success_timestamp_seconds";
      };
    };
    systemd.services.portablevps-deploy-report-failure = {
      description = "Report a failed system deploy to the telemetry gateway";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${reportMetric} portablevps_deploy_last_failure_timestamp_seconds";
      };
    };

    # The unattended pull-upgrade reports its own outcome: success after a clean
    # switch, failure the moment the run fails (it's unattended, so publish
    # immediately rather than waiting for a success metric to go stale).
    systemd.services.nixos-upgrade = lib.mkIf config.portablevps.autoUpgrade.enable {
      serviceConfig.ExecStartPost = "${pkgs.systemd}/bin/systemctl start portablevps-deploy-report-success.service";
      onFailure = [ "portablevps-deploy-report-failure.service" ];
    };
  };
}
