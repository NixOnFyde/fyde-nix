{
  config,
  lib,
  ...
}:
let
  shell = config.hardware.fydetabduo.shell;
in
{
  options.hardware.fydetabduo.shell.audio.enable = lib.mkOption {
    type = lib.types.bool;
    default = shell.enable;
    description = ''
      The pipewire audio stack and rtkit. Defaults to following
      hardware.fydetabduo.shell.enable; set it independently to include or
      exclude just this part.
    '';
  };

  config = lib.mkIf shell.audio.enable {
    # Audio
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;

      extraConfig.pipewire = {
        "10-clock-rates" = {
          "context.properties" = {
            "default.clock.rate" = 48000;
            "default.clock.quantum" = 1024; # Higher buffer prevents under-runs
            "default.clock.min-quantum" = 512;
            "default.clock.max-quantum" = 2048;
          };
        };
      };
    };

    # The greeter does not need audio; avoid starting PipeWire/WirePlumber in
    # the greeter user session while labwc and ReGreet are launching.
    systemd.user.services.pipewire.unitConfig.ConditionUser = "!greeter";
    systemd.user.services.wireplumber.unitConfig.ConditionUser = "!greeter";
    systemd.user.services.pipewire-pulse.unitConfig.ConditionUser = "!greeter";
    systemd.user.sockets.pipewire.unitConfig.ConditionUser = "!greeter";
    systemd.user.sockets.pipewire-pulse.unitConfig.ConditionUser = "!greeter";
  };
}
