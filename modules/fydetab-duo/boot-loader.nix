{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.boot.loader.fydetabduo;

  bootCmd = pkgs.writeText "fydetab-duo-boot.cmd" ''
    setenv bootpart ${toString cfg.partitionNumbers.esp}
    setenv rootpart ${toString cfg.partitionNumbers.root}
    setenv fdtfile /dtbs/rockchip/rk3588s-fydetab_duo.dtb
    setenv linux_image /vmlinuz-fydetab
    setenv initrd /initramfs-fydetab.img

    part uuid ''${devtype} ''${devnum}:${toString cfg.partitionNumbers.root} root_uuid

    setenv bootargs rootfstype=${cfg.rootFilesystemType} rootwait rw root=PARTUUID=''${root_uuid} init=@INIT@/init ${lib.concatStringsSep " " config.boot.kernelParams}

    load ''${devtype} ''${devnum}:${toString cfg.partitionNumbers.esp} ''${kernel_addr_c} ''${linux_image}
    load ''${devtype} ''${devnum}:${toString cfg.partitionNumbers.esp} ''${fdt_addr_r} ''${fdtfile}
    load ''${devtype} ''${devnum}:${toString cfg.partitionNumbers.esp} ''${ramdisk_addr_r} ''${initrd}

    booti ''${kernel_addr_c} ''${ramdisk_addr_r}:''${filesize} ''${fdt_addr_r}
  '';

  kernelImage = "${config.boot.kernelPackages.kernel}/${config.system.boot.loader.kernelFile}";
  dtb = "${config.boot.kernelPackages.kernel}/dtbs/rockchip/rk3588s-fydetab_duo.dtb";

  # The vendor U-Boot is built with CONFIG_HUSH_PARSER=y and the default
  # CONFIG_SYS_MAXARGS=16. If the generated `setenv bootargs` line has more than
  # 16 argv tokens, U-Boot rejects it as CMD_RET_USAGE; hush then continues, so
  # `load`/`booti` still run with the stale bootargs (no root=, no init=) and
  # stage 1 fails. See docs/RECOVERY.md.
  #
  # Fixed prefix: setenv bootargs rootfstype=… rootwait rw root=… init=…
  bootargsFixedWords = 7;
  ubootMaxArgs = 16;
  kernelParamWords = builtins.length (
    builtins.filter (word: word != "") (
      lib.splitString " " (lib.concatStringsSep " " config.boot.kernelParams)
    )
  );

  installHook = pkgs.writeShellScript "fydetabduo-install-bootloader" ''
    set -euo pipefail

    PATH="${pkgs.coreutils}/bin:${pkgs.util-linux}/bin:${pkgs.gnused}/bin"

    top=$1

    # `boot.loader.external` passes the system being activated. A specialisation
    # is a sibling store path, not a subdirectory of the base system. Writing it
    # into the shared boot script would make the specialisation the permanent
    # boot default. If `$top` is one of the current base system's
    # specialisations, use the base system for the kernel, initrd, and init=.
    boot_system=$top
    base_system=$(readlink -f /nix/var/nix/profiles/system 2>/dev/null || true)
    if [ -n "$base_system" ] && [ -d "$base_system/specialisation" ]; then
      for specialisation in "$base_system"/specialisation/*; do
        if [ "$(readlink -f "$specialisation")" = "$top" ]; then
          boot_system=$base_system
          break
        fi
      done
    fi

    esp=${cfg.mountPath}
    esp_num=${toString cfg.partitionNumbers.esp}

    test -d "$esp" || {
      echo "refusing to operate: ${cfg.mountPath} is not mounted (mount your ESP there first)" >&2
      exit 1
    }

    # U-Boot always loads boot files from the ESP on the disk it booted from.
    # /boot might be mounted from a different disk (e.g., eMMC ESP mounted
    # when booting from microSD). We must write to the ESP on the same disk
    # as the root filesystem (/), which is the disk U-Boot booted from.
    root_dev=$(findmnt -rno SOURCE / 2>/dev/null | sed 's/\[.*//')

    if [ -z "$root_dev" ]; then
      # Fallback: use the ESP we're already mounted on
      work="$esp"
    else
      disk=$(lsblk -rno PKNAME "$root_dev" 2>/dev/null)

      if [ -n "$disk" ]; then
        esp_dev="/dev/''${disk}p''${esp_num}"

        if [ "$(findmnt -rno SOURCE "$esp" 2>/dev/null)" = "$esp_dev" ]; then
          work="$esp"
        else
          work=$(mktemp -d)
          trap 'umount "$work" 2>/dev/null || true; rmdir "$work" 2>/dev/null || true' EXIT

          if mount "$esp_dev" "$work" 2>/dev/null; then
            echo "note: /boot mounted from different device; writing boot files to $esp_dev" >&2
          else
            echo "refusing to update boot files: could not mount the ESP on the root disk ($esp_dev)" >&2
            exit 1
          fi
        fi
      else
        work="$esp"
      fi
    fi

    echo "updating FydeTab Duo boot files in $work..."

    cp "$boot_system/kernel" "$work/vmlinuz-fydetab.tmp"
    cp "$boot_system/initrd" "$work/initramfs-fydetab.img.tmp"
    mkdir -p "$work/dtbs/rockchip"
    cp ${dtb} "$work/dtbs/rockchip/rk3588s-fydetab_duo.dtb.tmp"
    mv -f "$work/vmlinuz-fydetab.tmp" "$work/vmlinuz-fydetab"
    mv -f "$work/initramfs-fydetab.img.tmp" "$work/initramfs-fydetab.img"
    mv -f "$work/dtbs/rockchip/rk3588s-fydetab_duo.dtb.tmp" \
          "$work/dtbs/rockchip/rk3588s-fydetab_duo.dtb"

    sed "s|@INIT@|$boot_system|g" ${bootCmd} > "$work/boot.cmd.tmp"
    ${pkgs.rk-boot-script}/bin/rk-mkimage "$work/boot.cmd.tmp" "$work/boot.scr.tmp" "NixOS FydeTab Duo"
    mv -f "$work/boot.scr.tmp" "$work/boot.scr"
    mv -f "$work/boot.cmd.tmp" "$work/boot.cmd"

    sync
    echo "FydeTab Duo boot files updated."
  '';
in
{
  options.boot.loader.fydetabduo = {
    enable = lib.mkOption {
      default = false;
      type = lib.types.bool;
      description = ''
        Whether to configure the FydeTab Duo boot sys (vendor U-Boot +
        FAT32 ESP with boot.scr). Installs kernel, initrd, DTB, and boot
        scripts to the ESP on every activation.
      '';
    };

    mountPath = lib.mkOption {
      type = lib.types.str;
      default = "/boot";
      description = "Where the ESP (partition 2, FAT32) is mounted.";
    };

    partitionNumbers = {
      esp = lib.mkOption {
        type = lib.types.int;
        default = 2;
        description = "GPT partition number of the ESP. Must match images built by this flake.";
      };
      root = lib.mkOption {
        type = lib.types.int;
        default = 3;
        description = "GPT partition number of the root filesystem. Must match images built by this flake.";
      };
    };

    rootFilesystemType = lib.mkOption {
      type = lib.types.enum [
        "ext4"
        "btrfs"
      ];
      default = "btrfs";
      description = "fstype passed as rootfstype=/rootflags= on the kernel cmdline. Images built by this flake use btrfs (snapshots); ext4 is available if wanted.";
    };

    btrfsSubvolume = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "@";

      description = ''
        When rootFilesystemType=btrfs: subvolume mounted as root (passed as
        rootflags=subvol=<name>). Leave null to boot the filesystem's
        *default* subvolume (what this flake's images ship), so snapshots can
        be rolled back by changing the default subvolume.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !config.boot.isContainer;
        message = "boot.loader.fydetabduo is not available in NixOS containers.";
      }
      {
        assertion =
          cfg.rootFilesystemType != "btrfs" || cfg.btrfsSubvolume == null || cfg.btrfsSubvolume != "";
        message = "boot.loader.fydetabduo.btrfsSubvolume must not be empty.";
      }
      {
        assertion = bootargsFixedWords + kernelParamWords <= ubootMaxArgs;
        message = ''
          boot.loader.fydetabduo: the generated `setenv bootargs` line has
          ${toString (bootargsFixedWords + kernelParamWords)} argv tokens, but the
          vendor U-Boot is limited to CONFIG_SYS_MAXARGS=${toString ubootMaxArgs}.
          U-Boot would reject the line and continue with stale bootargs, leaving
          stage 1 without root= or init=. Remove a kernel parameter, or raise the
          limit in the vendor U-Boot build.
        '';
      }
    ];

    boot.loader.external.enable = true;
    boot.loader.external.installHook = installHook;

    boot.loader.grub.enable = false;
    boot.loader.systemd-boot.enable = false;

    fileSystems.${cfg.mountPath} = lib.mkDefault {
      device = "/dev/disk/by-label/ESP";
      fsType = "vfat";
      options = [
        "fmask=0077"
        "dmask=0077"
      ];
    };

    boot.kernelParams =
      let
        subvol = lib.optionalString (cfg.btrfsSubvolume != null) "subvol=${cfg.btrfsSubvolume}";
      in
      lib.mkAfter (
        lib.optionals (cfg.rootFilesystemType == "btrfs" && cfg.btrfsSubvolume != null) [
          "rootflags=${subvol}"
        ]
      );

    system.build.fydetabBootAssets = {
      inherit bootCmd;
      kernelImage = kernelImage;
      initrd = "${config.system.build.initialRamdisk}/initrd";
      inherit dtb;
    };
  };
}
