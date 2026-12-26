# Home Assistant in a Podman container rather than the native services.home-assistant module: the image installs
# integration dependencies at runtime, so integrations added in the UI work without a rebuild.
# configuration.yaml and packages/ come from Nix; everything else in configDir (.storage, automations.yaml, …) is
# UI-managed state. Back it up, Nix doesn't manage it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.homeAssistant;

  # HA's default configuration.yaml, plus packages/. Custom YAML tags rule out pkgs.formats.yaml.
  configurationYaml = pkgs.writeText "configuration.yaml" ''
    default_config:

    frontend:
      themes: !include_dir_merge_named themes

    automation: !include automations.yaml
    script: !include scripts.yaml
    scene: !include scenes.yaml

    homeassistant:
      packages: !include_dir_named packages
  '';

  matterNetworking = cfg.matterServer.enable || cfg.matterHub.enable;

  # Stopped for the backup, so the recorder database and .storage are copied consistently.
  backupUnits = [
    "podman-homeassistant.service"
  ]
  ++ lib.optional cfg.matterServer.enable "matterjs-server.service"
  ++ lib.optional cfg.matterHub.enable "home-assistant-matter-hub.service";
  systemctl = "${config.systemd.package}/bin/systemctl";

  # Secret name → target file and the unit to restart after writing it. hosts/weaver/push-secrets.sh renders
  # secrets/<name>.tpl from 1Password and pipes it to this helper over SSH.
  secretTargets = {
    "secrets.yaml" = {
      path = "${cfg.configDir}/secrets.yaml";
      restart = "podman-homeassistant.service";
    };
    "home-assistant-matter-hub-token" = {
      path = cfg.matterHub.accessTokenFile;
      restart = lib.optionalString cfg.matterHub.enable "home-assistant-matter-hub.service";
    };
    "restic-home-assistant-repository".path = cfg.backup.repositoryFile;
    "restic-home-assistant-password".path = cfg.backup.passwordFile;
    "restic-home-assistant-env".path = cfg.backup.environmentFile;
    "restic-home-assistant-gcs-key.json".path = cfg.backup.gcsKeyFile;
  };

  installSecretPath = "/run/current-system/sw/bin/install-home-assistant-secret";
  installSecret = pkgs.writeShellApplication {
    name = "install-home-assistant-secret";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      restart=""
      case "''${1:-}" in
      ${lib.concatStrings (
        lib.mapAttrsToList (name: t: ''
          ${lib.escapeShellArg name})
            target=${lib.escapeShellArg t.path}
            restart=${lib.escapeShellArg (t.restart or "")}
            ;;
        '') secretTargets
      )}
        *)
          echo "unknown secret: ''${1:-}" >&2
          exit 1
          ;;
      esac

      dir=$(dirname "$target")
      [ -d "$dir" ] || install -d -m 700 "$dir"
      tmp=$(mktemp "$target.XXXXXX")
      trap 'rm -f "$tmp"' EXIT
      cat >"$tmp"
      if [ ! -s "$tmp" ]; then
        echo "empty input, $target left unchanged" >&2
        exit 1
      fi
      chmod 600 "$tmp"
      mv "$tmp" "$target"
      echo "wrote $target"

      if [ -n "$restart" ]; then
        ${systemctl} restart "$restart"
        echo "restarted $restart"
      fi
    '';
  };
in
{
  options.my.homeAssistant = {
    enable = lib.mkEnableOption "Home Assistant in a Podman container";
    image = lib.mkOption {
      type = lib.types.str;
      example = "ghcr.io/home-assistant/home-assistant:2026.12.1@sha256:<digest>";
      description = "Container image. Pin it by digest so the flake commit fixes the version.";
    };
    configDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/home-assistant";
      description = "Host directory mounted at /config.";
    };
    packagesDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "./home-assistant";
      description = "Directory of Home Assistant package YAML files, mounted read-only at /config/packages.";
    };
    devices = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "/dev/serial/by-id/usb-<stick>:/dev/ttyUSB0" ];
      description = "Host devices passed into the container, such as Zigbee or Z-Wave sticks.";
    };

    matterServer.enable = lib.mkEnableOption "matterjs-server for Home Assistant's Matter integration, at ws://localhost:5580/ws";

    matterHub = {
      enable = lib.mkEnableOption "Home Assistant Matter Hub, which exposes Home Assistant entities to other Matter controllers (Apple Home, Google Home) as a bridge";
      accessTokenFile = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/secrets/home-assistant-matter-hub-token";
        description = "File holding a Home Assistant long-lived access token. The service is skipped until it exists.";
      };
    };

    backup = {
      enable = lib.mkEnableOption "nightly restic backups of the Home Assistant and Matter state directories";
      repositoryFile = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/secrets/restic-home-assistant-repository";
        description = "File holding the restic repository location. The backup is skipped until it exists.";
      };
      passwordFile = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/secrets/restic-home-assistant-password";
        description = "File holding the restic repository password. The backup is skipped until it exists.";
      };
      environmentFile = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/secrets/restic-home-assistant-env";
        description = "systemd EnvironmentFile with GOOGLE_PROJECT_ID. The backup is skipped until it exists.";
      };
      gcsKeyFile = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/secrets/restic-home-assistant-gcs-key.json";
        description = "GCS service-account key (JSON). The backup is skipped until it exists.";
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        virtualisation.oci-containers = {
          backend = "podman";
          containers.homeassistant = {
            inherit (cfg) image devices;
            volumes = [
              "${cfg.configDir}:/config"
              "${configurationYaml}:/config/configuration.yaml:ro"
              "/run/dbus:/run/dbus:ro"
            ]
            ++ lib.optional (cfg.packagesDir != null) "${cfg.packagesDir}:/config/packages:ro";
            environment.TZ = config.time.timeZone;
            extraOptions = [
              "--network=host" # for mDNS/SSDP discovery and HomeKit.
              "--cap-add=NET_RAW" # DHCP discovery's raw socket
            ];
          };
        };

        # HA only writes its default files when configuration.yaml is missing, which the mount above prevents.
        systemd.tmpfiles.rules = [
          "d ${cfg.configDir} 0750 root root -"
          "d ${cfg.configDir}/packages 0755 root root -"
          "d ${cfg.configDir}/themes 0755 root root -"
          "f ${cfg.configDir}/automations.yaml 0644 root root - []"
          "f ${cfg.configDir}/scripts.yaml 0644 root root -"
          "f ${cfg.configDir}/scenes.yaml 0644 root root -"
        ];

        networking.firewall.allowedTCPPorts = [ 8123 ];

        # Removes images left behind by Home Assistant updates. Skipped while the container is down (backup, restart):
        # its --rm container is gone then, so prune -a would also remove the current image.
        systemd.services.podman-image-prune = {
          description = "Remove unused Podman images";
          after = [ "podman-homeassistant.service" ];
          serviceConfig.Type = "oneshot";
          script = ''
            if ${systemctl} is-active --quiet podman-homeassistant.service; then
              ${config.virtualisation.podman.package}/bin/podman image prune --all --force
            fi
          '';
        };
        systemd.timers.podman-image-prune = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "monthly";
            Persistent = true;
          };
        };

        environment.systemPackages = [ installSecret ];
        security.sudo.extraRules = [
          {
            users = [ config.my.user.name ];
            commands = [
              {
                command = installSecretPath;
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];
      }

      (lib.mkIf cfg.matterServer.enable {
        services.matterjs-server.enable = true;
      })

      (lib.mkIf cfg.matterHub.enable {
        services.home-assistant-matter-hub = {
          enable = true;
          openFirewall = true;
          inherit (cfg.matterHub) accessTokenFile;
          settings.homeAssistantUrl = "http://localhost:8123";
        };
        systemd.services.home-assistant-matter-hub = {
          # The token can only be created in the HA UI after onboarding.
          unitConfig.ConditionPathExists = cfg.matterHub.accessTokenFile;
          # The Hub exits when Home Assistant is unreachable, as it is while the container starts.
          wants = [ "podman-homeassistant.service" ];
          after = [ "podman-homeassistant.service" ];
          serviceConfig = {
            Restart = "on-failure";
            RestartSec = 30;
          };
        };
      })

      (lib.mkIf cfg.backup.enable {
        services.restic.backups.home-assistant = {
          initialize = true;
          inherit (cfg.backup) repositoryFile passwordFile;
          inherit (cfg.backup) environmentFile;
          # DynamicUser services keep their state under /var/lib/private.
          paths = [
            cfg.configDir
          ]
          ++ lib.optional cfg.matterServer.enable "/var/lib/private/matterjs-server"
          ++ lib.optional cfg.matterHub.enable "/var/lib/private/home-assistant-matter-hub";
          exclude = [ "${cfg.configDir}/home-assistant.log*" ];
          backupPrepareCommand = "${systemctl} stop ${lib.concatStringsSep " " backupUnits}";
          # Runs after a failed backup too.
          backupCleanupCommand = "${systemctl} start ${lib.concatStringsSep " " backupUnits}";
          timerConfig = {
            OnCalendar = "03:30";
            Persistent = true;
          };
          pruneOpts = [
            "--keep-daily 7"
            "--keep-weekly 5"
            "--keep-monthly 12"
          ];
        };
        systemd.services.restic-backups-home-assistant = {
          # Also exported by the restic-home-assistant wrapper.
          environment.GOOGLE_APPLICATION_CREDENTIALS = cfg.backup.gcsKeyFile;
          unitConfig.ConditionPathExists = [
            cfg.backup.repositoryFile
            cfg.backup.passwordFile
            cfg.backup.environmentFile
            cfg.backup.gcsKeyFile
          ];
        };
      })

      # Host requirements from matterjs-server's docs/os_requirements.md.
      (lib.mkIf matterNetworking {
        # Thread devices are reached through routes the border router announces as Route Information Options in IPv6
        # router advertisements; networkd installs them.
        networking.useNetworkd = true;

        # Sleepy Thread devices can answer long after the request; keep their conntrack entries alive.
        boot.kernelModules = [ "nf_conntrack" ];
        boot.kernel.sysctl = {
          "net.netfilter.nf_conntrack_udp_timeout" = 3700;
          "net.netfilter.nf_conntrack_udp_timeout_stream" = 3700;
        };

        # mDNS replies come from device addresses, so conntrack doesn't match them to the multicast query.
        networking.firewall.allowedUDPPorts = [ 5353 ];
      })
    ]
  );
}
