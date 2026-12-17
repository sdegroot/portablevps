# Mesh VPN contract. Selects a backend (NetBird or Tailscale) and exposes a
# small, backend-neutral interface that the rest of portablevps consumes:
# whether the VPN is enabled, its peer name, its network interface, and the
# systemd unit that establishes membership. Break-glass SSH, private service
# exposure, and the proxy firewall all read these instead of a specific VPN.
{ config, lib, ... }:

let
  cfg = config.portablevps.network;
in
{
  imports = [
    ./netbird.nix
    ./tailscale.nix
  ];

  options.portablevps.network = {
    enable = lib.mkEnableOption "mesh VPN connectivity";

    backend = lib.mkOption {
      type = lib.types.enum [ "netbird" "tailscale" ];
      default = "netbird";
      description = "Mesh VPN implementation to run on this host.";
    };

    name = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Peer name this host registers under on the mesh.";
    };

    interface = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Mesh VPN network interface. Set by the active backend; may be overridden.";
    };

    joinUnit = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "systemd unit that establishes mesh membership. Set by the active backend.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.interface != "" && cfg.joinUnit != "";
          message = "portablevps.network is enabled but backend ${cfg.backend} did not set interface/joinUnit.";
        }
      ];

      # dhcpcd must leave the mesh interface alone. When dhcpcd (re)starts while
      # the VPN is already up, it finds the VPN's address on the interface and
      # adopts it as a "static address" together with the mesh route. The next
      # clean stop of dhcpcd (a switch that restarts it) then deletes both, the
      # VPN does not put them back, and the host drops off the mesh while its
      # public network keeps working. Only a reboot recovered it. At boot dhcpcd
      # starts before the VPN, so the first dhcpcd stop after a boot is harmless;
      # any dhcpcd restart after that arms the trap. Seen on all four Forgejo
      # runners on 2026-12-16 (Epistola).
      networking.dhcpcd.denyInterfaces = [ cfg.interface ];
    })
    {
      # Nor should it manage container interfaces. On the runners Docker's
      # veth churn made dhcpcd 10.3.2 segfault dozens of times a week, and every
      # restart that followed re-adopted the mesh address (above). The uplink is
      # the only interface dhcpcd has to configure.
      networking.dhcpcd.denyInterfaces = [ "veth*" "br-*" "docker*" "podman*" "cni*" ];
    }
  ];
}
