{
  config,
  lib,
  pkgs,
  ...
}:
let
  shell = config.hardware.fydetabduo.shell;
  autoCfg = shell.power.autoProfile;
in
{
  options.hardware.fydetabduo.shell.power = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = shell.enable;
      description = ''
        Power management (upower + power-profiles-daemon for battery
        reporting). Defaults to following hardware.fydetabduo.shell.enable;
        set it independently to include or exclude just this part.
      '';
    };

    keyboardSleepKeyAction = lib.mkOption {
      type = lib.types.enum [
        "lock"
        "suspend"
        "ignore"
      ];
      default = "lock";
      description = ''
        Action for the keyboard's lock key. "lock" locks the built-in
        labwc session without suspending; "suspend" makes logind suspend;
        "ignore" leaves the key to (e.g., your own) compositor.
      '';
    };

    autoProfile = {
      enable = lib.mkEnableOption ''
        Automatically switch power profiles based on battery percentage.
        - Plugged in: performance
        - Above highThreshold: performance (CPU/GPU performance governor)
        - Between low and high: balanced (schedutil / simple_ondemand)
        - Below lowThreshold: power-saver (power-profiles-daemon power-saver)
      '';
      highThreshold = lib.mkOption {
        type = lib.types.int;
        default = 50;
        description = "Battery percentage above which performance mode activates.";
      };
      lowThreshold = lib.mkOption {
        type = lib.types.int;
        default = 20;
        description = "Battery percentage below which power-saver mode activates.";
      };
      forcePerformanceOnAC = lib.mkEnableOption ''
        Always use performance mode when plugged in,
        regardless of battery percentage.
      '';
      pollInterval = lib.mkOption {
        type = lib.types.int;
        default = 60;
        description = "Seconds between battery/AC checks.";
      };
    };
  };

  config = lib.mkIf shell.power.enable {
    # Power management (battery reporting for wayle)
    services.upower.enable = true;
    services.power-profiles-daemon.enable = true;

    # Physical power button (rk805 pwrkey): short press suspends (sleep),
    # long press still powers off. NixOS by default powers off on a short
    # press, which is wrong for a tablet.
    services.logind.settings.Login = {
      HandlePowerKey = "suspend";
      HandlePowerKeyLongPress = "poweroff";
      HandleSuspendKey = if shell.power.keyboardSleepKeyAction == "suspend" then "suspend" else "ignore";
    };

    # The keyboard's lock key uses the HID consumer "Power" usage (0x0C:0x30),
    # which the kernel maps to KEY_POWER - the same code as the physical power
    # button. logind would then suspend on it through HandlePowerKey, ignoring
    # keyboardSleepKeyAction. Remap it to KEY_SLEEP in the input layer so logind
    # actually honours our option and the compositor receives XF86Sleep.
    services.udev.extraHwdb = ''
      evdev:input:b0003v05ACp8502*
       KEYBOARD_KEY_c0030=sleep
    '';

    # power-profiles-daemon cannot give us a performance profile here:
    # that requires an ACPI platform-profile interface, which this SoC
    # does not expose. The CPU/GPU GOVERNORS do support it though,
    # so fydetab-perf switches them directly:
    #   fydetab-perf on        -> performance governor on all CPUs + GPU
    #   fydetab-perf off       -> back to schedutil / simple_ondemand
    #   fydetab-perf powersave -> powersave governor on all CPUs + GPU
    #   fydetab-perf status    -> "on" or "off"
    # A reboot will restore the default governors.
    # Passwordless via sudo (NOPASSWD rule below) is used so the wayle
    # bar toggle can switch it without any user interaction.

    # PPD-to-cpufreq bridge: power-profiles-daemon's placeholder driver
    # doesn't actually change CPU governors, so wayle-rs battery switches
    # do nothing. This system service watches PPD's D-Bus PropertiesChanged
    # signals and applies the corresponding cpufreq governor to all CPU
    # policies when ActiveProfile changes.
    systemd.services.fydetab-ppd-bridge = {
      description = "Bridge for power-profiles-daemon profiles to cpufreq governors";
      after = [ "power-profiles-daemon.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = pkgs.writeShellScript "fydetab-ppd-bridge" ''
          set -euo pipefail

          GDBUS="${lib.getExe' pkgs.glib "gdbus"}"
          LAST=""

          apply_profile() {
            local PROFILE="$1"
            if [ "$PROFILE" = "$LAST" ]; then
              return 0
            fi
            case "$PROFILE" in
              power-saver)
                for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
                  echo powersave >"$g" 2>/dev/null || true
                done
                for g in /sys/class/devfreq/*gpu*/governor; do
                  echo powersave >"$g" 2>/dev/null || true
                done
                echo "ppd-bridge: power-saver (powersave governor)"
                ;;
              balanced)
                for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
                  echo schedutil >"$g" 2>/dev/null || true
                done
                for g in /sys/class/devfreq/*gpu*/governor; do
                  echo simple_ondemand >"$g" 2>/dev/null || true
                done
                echo "ppd-bridge: balanced (schedutil governor)"
                ;;
              performance)
                for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
                  echo performance >"$g" 2>/dev/null || true
                done
                for g in /sys/class/devfreq/*gpu*/governor; do
                  echo performance >"$g" 2>/dev/null || true
                done
                echo "ppd-bridge: performance (performance governor)"
                ;;
              *)
                return 0
                ;;
            esac
            LAST="$PROFILE"
          }

          get_profile() {
            local raw=""
            raw=$("$GDBUS" call --system \
              --dest net.hadess.PowerProfiles \
              --object-path /net/hadess/PowerProfiles \
              --method org.freedesktop.DBus.Properties.Get \
              net.hadess.PowerProfiles ActiveProfile 2>/dev/null) || return 1
            [[ "$raw" == *"'"* ]] || return 1
            raw="''${raw#*\'}"
            raw="''${raw%%\'*}"
            [ -n "$raw" ] || return 1
            printf '%s\n' "$raw"
          }

          # Subscribe before reading the current profile so a change during
          # startup is not missed. A blocking D-Bus monitor uses no CPU while
          # idle, unlike the old two-second powerprofilesctl polling loop.
          exec 3< <("$GDBUS" monitor --system \
            --dest net.hadess.PowerProfiles \
            --object-path /net/hadess/PowerProfiles 2>/dev/null)
          IFS= read -r _ <&3 || true

          attempts=0
          until PROFILE=$(get_profile); do
            attempts=$((attempts + 1))
            if [ "$attempts" -ge 40 ]; then
              echo "ppd-bridge: failed to read ActiveProfile" >&2
              exit 1
            fi
            sleep 0.5
          done
          apply_profile "$PROFILE"

          while IFS= read -r line <&3; do
            case "$line" in
              *PropertiesChanged*)
                if PROFILE=$(get_profile); then
                  apply_profile "$PROFILE"
                fi
                ;;
            esac
          done

          # If the monitor exits, fail so systemd restarts the bridge.
          exit 1
        '';
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "fydetab-perf" ''
        set -euo pipefail

        # The governors are root-owned, so without this check just running
        # `fydetab-perf on` would print one "permission denied" per policy
        # which is a lot of spam and it would also still just exit 0.
        require_root() {
          if [ "$(id -u)" -ne 0 ]; then
            echo "error: fydetab-perf $1 needs root: run 'sudo fydetab-perf $1'" >&2
            exit 1
          fi
        }

        # Write $1 to every path in the remaining arguments, skipping
        # unmatched globs and warning (instead of failing) on read-only paths.
        set_value() {
          local value="$1" path
          shift
          for path in "$@"; do
            [ -e "$path" ] || continue
            if ! { printf '%s\n' "$value" >"$path"; } 2>/dev/null; then
              echo "warning: failed to write $value to $path" >&2
            fi
          done
        }

        case "''${1:-}" in
        on)
          require_root on
          set_value performance /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
          set_value performance /sys/class/devfreq/*gpu*/governor
          echo "performance mode ON"
          ;;
        off)
          require_root off
          set_value schedutil /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
          set_value simple_ondemand /sys/class/devfreq/*gpu*/governor
          echo "performance mode OFF"
          ;;
        powersave)
          require_root powersave
          set_value powersave /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor
          set_value powersave /sys/class/devfreq/*gpu*/governor
          echo "power-save mode ON"
          ;;
        status)
          if [ "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)" = performance ]; then
            echo on
          else
            echo off
          fi
          ;;
        *)
          echo "usage: fydetab-perf {on|off|powersave|status}" >&2
          exit 2
          ;;
        esac
      '')
    ];

    security.sudo.extraRules = [
      {
        groups = [ "wheel" ];
        commands = [
          {
            command = "/run/current-system/sw/bin/fydetab-perf";
            options = [ "NOPASSWD" ];
          }
        ];
      }
      {
        groups = [ "wheel" ];
        commands = [
          {
            command = "${pkgs.power-profiles-daemon}/bin/powerprofilesctl";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];

    # Auto power profile switching
    systemd.user.services.fydetab-auto-profile = lib.mkIf autoCfg.enable {
      description = "Auto power profile switching based on battery percentage";
      after = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = pkgs.writeShellScript "fydetab-auto-profile" ''
          PERF="/run/current-system/sw/bin/fydetab-perf"
          PPD="${pkgs.power-profiles-daemon}/bin/powerprofilesctl"
          GDBUS="${lib.getExe' pkgs.glib "gdbus"}"
          SUDO="/run/wrappers/bin/sudo"
          STATE_FILE="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/auto-profile-state"
          HIGH=${toString autoCfg.highThreshold}
          LOW=${toString autoCfg.lowThreshold}
          POLL=${toString autoCfg.pollInterval}
          FORCE_PERF_AC=${if autoCfg.forcePerformanceOnAC then "1" else "0"}
          BAT_CAPACITY="/sys/class/power_supply/sbs-5-000b/capacity"
          BAT_STATUS="/sys/class/power_supply/sbs-5-000b/status"

          read_sysfs() {
            local value=""
            IFS= read -r value < "$1" 2>/dev/null || true
            printf '%s\n' "$value"
          }

          get_battery_pct() {
            read_sysfs "$BAT_CAPACITY"
          }

          is_on_ac() {
            local s
            s=$(read_sysfs "$BAT_STATUS")
            [ "$s" = "Charging" ] || [ "$s" = "Full" ]
          }

          cpu_governor() {
            read_sysfs /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor
          }

          target_profile() {
            local pct
            pct=$(get_battery_pct)
            [ -z "$pct" ] && return 1
            if [ "$FORCE_PERF_AC" = "1" ] && is_on_ac; then
              echo performance
            elif [ "$pct" -ge "$HIGH" ]; then
              echo performance
            elif [ "$pct" -le "$LOW" ]; then
              echo power-saver
            else
              echo balanced
            fi
          }

          ppd_active_profile() {
            local raw
            raw=$("$GDBUS" call --system \
              --dest net.hadess.PowerProfiles \
              --object-path /net/hadess/PowerProfiles \
              --method org.freedesktop.DBus.Properties.Get \
              net.hadess.PowerProfiles ActiveProfile 2>/dev/null) || return 1
            [[ "$raw" == *"'"* ]] || return 1
            raw="''${raw#*\'}"
            raw="''${raw%%\'*}"
            [ -n "$raw" ] || return 1
            printf '%s\n' "$raw"
          }

          # Compare both the governor and PPD profile so a previous
          # power-saver profile (powersave governor) is not mistaken for
          # balanced (schedutil), and a stale PPD profile gets corrected.
          actual_profile() {
            local gov
            case "$1" in
              power-saver)
                gov=$(cpu_governor)
                if [ "$gov" = "powersave" ] &&
                  [ "$(ppd_active_profile 2>/dev/null)" = "power-saver" ]; then
                  echo power-saver
                else
                  echo other
                fi
                ;;
              balanced)
                gov=$(cpu_governor)
                if [ "$gov" = "schedutil" ] &&
                  [ "$(ppd_active_profile 2>/dev/null)" = "balanced" ]; then
                  echo balanced
                else
                  echo other
                fi
                ;;
              performance)
                if [ "$(cpu_governor)" = "performance" ]; then
                  echo performance
                else
                  echo other
                fi
                ;;
            esac
          }

          apply_profile() {
            local target current
            target=$(target_profile) || return
            current=$(actual_profile "$target")
            [ "$target" = "$current" ] && return

            mkdir -p "$(dirname "$STATE_FILE")"
            case "$target" in
              performance)
                "$SUDO" -n "$PERF" on || return
                ;;
              balanced)
                if [ "$(ppd_active_profile 2>/dev/null)" != "balanced" ]; then
                  "$SUDO" -n "$PPD" set balanced || true
                fi
                "$SUDO" -n "$PERF" off || return
                ;;
              power-saver)
                if [ "$(ppd_active_profile 2>/dev/null)" != "power-saver" ]; then
                  "$SUDO" -n "$PPD" set power-saver || true
                fi
                "$SUDO" -n "$PERF" powersave || return
                ;;
            esac
            echo "$target" > "$STATE_FILE"
          }

          while true; do
            apply_profile
            sleep "$POLL"
          done
        '';
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
  };
}
