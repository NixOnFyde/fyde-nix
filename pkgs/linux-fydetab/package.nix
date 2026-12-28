{
  lib,
  runCommand,
  fetchFromGitHub,
  linuxKernel,
  features ? { },
  kernelPatches ? [ ],
  randstructSeed ? "",
}:
let
  fydetabPatches = [
    {
      name = "selinux-drop-duplicate-DONTAUDIT-definition";
      patch = ./0001-selinux-drop-duplicate-DONTAUDIT-definition.patch;
    }
    {
      name = "rknpu-add-npu-driver";
      patch = ./0002-rknpu-add-npu-driver.patch;
    }
    {
      name = "rknpu-fix-build-for-6.12";
      patch = ./0003-rknpu-fix-build-for-6.12.patch;
    }
    {
      name = "rknpu-fix-pm_runtime-cleanup";
      patch = ./0004-rknpu-fix-pm_runtime-cleanup.patch;
    }
    {
      name = "rk-iommu-fix-unbalanced-pm-runtime";
      patch = ./0005-rk-iommu-fix-unbalanced-pm-runtime.patch;
    }
    {
      name = "tcpci-husb311-fix-drp-role-negotiation";
      patch = ./0006-tcpci-husb311-fix-drp-role-negotiation.patch;
    }
    {
      name = "brcmfmac-add-bcm43752-pcie-support";
      patch = ./0008-brcmfmac-add-bcm43752-pcie-support.patch;
    }
    {
      name = "brcmfmac-43752-random-seed";
      patch = ./0009-brcmfmac-43752-random-seed.patch;
    }
    {
      name = "brcmfmac-ap6275p-skip-d3-mailbox";
      patch = ./0010-brcmfmac-ap6275p-skip-d3-mailbox.patch;
    }
    {
      name = "bq25700-charge-control-limit";
      patch = ./0011-bq25700-charge-control-limit.patch;
    }
    {
      name = "sdhci-dwcmshc-add-cqe-support-for-rk35xx";
      patch = ./0012-sdhci-dwcmshc-add-cqe-support-for-rk35xx.patch;
    }
    {
      name = "bq25700-fix-legacy-usb-charger-detection";
      patch = ./0013-bq25700-fix-legacy-usb-charger-detection.patch;
    }
    {
      name = "rockchip-typec-role-extcon";
      patch = ./0014-rockchip-typec-role-extcon.patch;
    }
    {
      name = "arm64-dts-fydetab-duo-enable-emmc-cqe";
      patch = ./0015-arm64-dts-fydetab-duo-enable-emmc-cqe.patch;
    }
    {
      name = "mm-swapfile-fix-swapoff-mapping-check";
      patch = ./0016-mm-swapfile-fix-swapoff-mapping-check.patch;
    }
  ];

  allKernelPatches = fydetabPatches ++ kernelPatches;
in
(linuxKernel.buildLinux rec {
  inherit
    features
    randstructSeed
    ;

  kernelPatches = allKernelPatches;

  version = "6.12.43";
  modDirVersion = version;
  pname = "linux-fydetab";

  src = runCommand "linux-fydetabduo-src" { } ''
    cp -r ${
      fetchFromGitHub {
        owner = "NixOnFyde";
        repo = "linux-fydetabduo";
        rev = "d3afa2e0da9b98db0969234bfa5a3c6138c082b3";
        hash = "sha256-Su6gbAW+DlupAyZWnxzu5q6quI7nyM/NP4IvsQtcNlQ=";
      }
    } $out
    chmod -R u+w $out
  '';

  defconfig = "fydetabduo_defconfig";

  enableCommonConfig = false;

  # Stick to the vendor defconfig instead of turning every unspecified
  # default-n tristate into a module. autoModules pulled in AMD/Radeon GPU
  # drivers that fail to build with GCC 16.
  autoModules = false;

  structuredExtraConfig = with lib.kernel; {
    STATIC_USERMODEHELPER = no;

    SECURITY_LOADPIN = no;

    DPM_WATCHDOG = no;

    # The vendor defconfig enables DWARF5, but nixpkgs strips debug info
    # from vmlinux and modules anyway; skip generating it in the first place.
    DEBUG_INFO_NONE = yes;

    # Keep hung-task warnings from triggering a kernel panic and data loss.
    BOOTPARAM_HUNG_TASK_PANIC = no;

    DRM_PANTHOR = module;

    FW_LOADER_COMPRESS = yes;
    FW_LOADER_COMPRESS_ZSTD = yes;

    MALI = no;

    HIBERNATION = yes;
    DISK_BASED_SWAP = yes;

    BCMDHD = no;

    ROCKCHIP_DW_HDCP2 = no;

    ROCKCHIP_DP_MST_AUX_CLIENT = no;

    ROCKCHIP_MMC_VENDOR_STORAGE = no;

    RD_GZIP = yes;
    RD_ZSTD = yes;

    FRAMEBUFFER_CONSOLE = yes;

    SECURITY_SELINUX = yes;
    SECURITY_SELINUX_BOOTPARAM = yes;
    SECURITY_SELINUX_DEVELOP = yes;
    SECURITY_SELINUX_PERMISSIVE_DONTAUDIT = yes;
    SECURITY_APPARMOR = yes;
    SECURITY_YAMA = yes;
    SECURITY_SAFESETID = yes;

    BTRFS_FS = module;

    # Standard features previously enabled by autoModules or Kconfig defaults
    # that the system relies on.
    AUTOFS_FS = module; # systemd NFS automounts
    MMC_BLOCK = module; # eMMC root and /boot
    KEYBOARD_ATKBD = module; # loaded unconditionally by NixOS
    SERIAL_DEV_BUS = module; # hci_uart/serdev support
    BT_BNEP = module; # Bluetooth PAN profile

    # Podman mounts /dev/mqueue, and systemd/containers benefit from the
    # memory cgroup controller.
    POSIX_MQUEUE = yes;
    MEMCG = yes;

    # systemd's pids controller (TasksMax=) needs CGROUP_PIDS.
    CGROUP_PIDS = yes;

    # The NixOS firewall and Docker use iptables-nft, which needs the
    # nftables families for IPv4/IPv6 (not just the inet family).
    NF_TABLES = module;
    NF_TABLES_INET = yes;
    NF_TABLES_IPV4 = yes;
    NF_TABLES_IPV6 = yes;
    NFT_COMPAT = module;
    NFT_LOG = module;
    NFT_LIMIT = module;
    NFT_CT = module;
    NFT_NAT = module;
    NFT_MASQ = module;
    NFT_REJECT = module;
    NFT_FIB_INET = module;
    NFT_FIB_IPV4 = module;
    NFT_FIB_IPV6 = module;
    NETFILTER_XT_TARGET_LOG = module;
    NETFILTER_XT_MATCH_MULTIPORT = module;
    NETFILTER_XT_MATCH_RECENT = module;
    NETFILTER_XT_MATCH_HL = module;
    BRIDGE_NETFILTER = module;
    IP6_NF_MATCH_RT = module;

    ROCKCHIP_RKNPU = module;
    ROCKCHIP_RKNPU_DRM_GEM = yes;
    ROCKCHIP_RKNPU_DEBUG_FS = yes;
  };

  extraMeta = {
    description = "Linux kernel for the FydeTab Duo (RK3588S tablet)";
    platforms = [ "aarch64-linux" ];
  };
}).overrideAttrs
  (_: {
    # Kernel modules are ELF relocatable objects (ET_REL), which patchelf
    # cannot process; skip the RPATH fixup hook to avoid hundreds of warnings.
    dontPatchELF = true;
  })
