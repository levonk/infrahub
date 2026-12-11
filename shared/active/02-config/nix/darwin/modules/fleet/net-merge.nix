# net-merge — multi-adapter connection balancing for macOS fleet hosts.
#
# The upstream project does not ship a nix-darwin module. This module packages
# the pinned upstream universal macOS binary in the Nix store, then mirrors
# the upstream macOS privilege model declaratively:
#
#   1. a root-owned copy lives at /opt/net-merge/bin/net-merge (the upstream
#      fallback path used when /usr/local/bin is not root-only);
#   2. the primary user may run exactly `<copy> tray` and `<copy> cleanup`
#      through passwordless sudo;
#   3. an optional per-user LaunchAgent starts the tray at sign-in.
#
# The root-owned copy is required: unlike Linux, macOS has no file-capability
# mechanism that would let the unprivileged Nix-store binary create utun
# devices and routes. Copying from the immutable Nix store keeps the binary
# content Nix-managed while matching upstream's security constraints.
{ config, pkgs, lib, ... }:
let
  cfg = config.services.net-merge;
  label = "io.github.rohit267.net-merge";

  net-merge-package = pkgs.stdenvNoCC.mkDerivation rec {
    pname = "net-merge";
    version = "0.4.5";

    src = pkgs.fetchurl {
      url = "https://github.com/net-merge/net-merge/releases/download/v${version}/net-merge-macos-universal.tar.gz";
      hash = "sha256:uj2oApnCVhsPvIc+391zGcchlYlho1Lfu9bTMZr+T9w=";
    };

    sourceRoot = ".";

    installPhase = ''
      runHook preInstall
      mkdir -p $out/bin
      cp net-merge $out/bin/net-merge
      chmod 0755 $out/bin/net-merge
      runHook postInstall
    '';

    meta = {
      description = "Use all network adapters at once by balancing connections across them";
      homepage = "https://github.com/net-merge/net-merge";
      license = lib.licenses.mit;
      mainProgram = "net-merge";
      platforms = lib.platforms.darwin;
      sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    };
  };

  install-root-copy = pkgs.writeShellScript "net-merge-install-root-copy" ''
    set -euo pipefail

    src="${cfg.package}/bin/net-merge"
    dest="${cfg.rootCopyPath}"
    dest_dir="$(dirname "$dest")"
    tmp="$dest.new"
    copy_updated=0

    # The copy is executed as root through sudo. Match upstream's install
    # invariant: every ancestor directory must be root-owned and not writable
    # by group or others, otherwise a non-root user could replace the binary.
    validate_root_only() {
      d="$1"
      while [ "$d" != "/" ]; do
        if [ ! -d "$d" ]; then
          echo "net-merge: ancestor $d is not a directory" >&2
          exit 1
        fi
        set -- $(${pkgs.coreutils}/bin/stat -L -c '%u %a' "$d")
        owner="$1"
        mode="$2"
        if [ "$owner" != "0" ] || [ $((8#$mode & 022)) -ne 0 ]; then
          echo "net-merge: ancestor $d is writable by non-root users; refusing root-run binary" >&2
          exit 1
        fi
        d="$(dirname "$d")"
      done
    }

    mkdir -p "$dest_dir"
    validate_root_only "$dest_dir"

    # A symlink is never a valid root-owned copy. Remove it before cmp can
    # accidentally follow it and decide the content is already correct.
    if [ -L "$dest" ]; then
      rm -f "$dest"
    fi

    if ! cmp -s "$src" "$dest" 2>/dev/null; then
      rm -f "$tmp"
      cp "$src" "$tmp"
      chown root:wheel "$tmp"
      chmod 0755 "$tmp"
      mv "$tmp" "$dest"
      copy_updated=1
      echo "net-merge: updated root-owned copy at $dest"
    fi

    # cmp only compares bytes. Reassert the security metadata even when the
    # bytes already match, so a manually altered copy cannot stay writable
    # or owned by a non-root user.
    chown root:wheel "$dest"
    chmod 0755 "$dest"

    # Replacing the binary does not affect the already-running tray process.
    # When the copy changes, restart the user agent in place so the tray does
    # not keep the old executable mapped until the next sign-in or reboot.
    if [ "$copy_updated" -eq 1 ]; then
      uid="$(id -u '${cfg.user}' 2>/dev/null || true)"
      if [ -n "$uid" ]; then
        service="gui/$uid/${label}"
        if launchctl print "$service" >/dev/null 2>&1; then
          echo "net-merge: restarting $service to load the updated binary"
          launchctl kickstart -k "$service"
        fi
      fi
    fi
  '';
in
{
  options.services.net-merge = {
    enable = lib.mkEnableOption "net-merge multi-adapter connection balancing";

    package = lib.mkOption {
      type = lib.types.package;
      default = net-merge-package;
      defaultText = lib.literalExpression "pkgs.net-merge (pinned upstream universal binary)";
      description = "The net-merge package whose binary is installed.";
    };

    autostart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Start the net-merge tray when the primary user signs in. The tray runs
        through passwordless sudo because creating utun devices and routes
        requires root on macOS.
      '';
    };

    user = lib.mkOption {
      type = lib.types.strMatching "^[A-Za-z0-9._-]+$";
      default = config.system.primaryUser or "";
      description = ''
        User allowed to start the tray passwordlessly and whose graphical
        session receives the LaunchAgent. Defaults to system.primaryUser.
      '';
    };

    rootCopyPath = lib.mkOption {
      type = lib.types.path;
      default = "/opt/net-merge/bin/net-merge";
      description = ''
        Root-owned binary copy used by sudo and the LaunchAgent. The default
        is upstream's secure fallback path; /usr/local/bin is group-writable
        by Homebrew on Intel Macs and is therefore not safe for a root-run
        passwordless binary.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.user != "";
        message = "services.net-merge.user must not be empty (set system.primaryUser or services.net-merge.user).";
      }
    ];

    environment.systemPackages = [ cfg.package ];

    # Keep this deliberately narrow. Do not use wildcards: upstream's own
    # installer explains that `tray *` would let the user overwrite files as
    # root through net-merge flags.
    environment.etc."sudoers.d/net-merge".text = ''
      # Managed by nix-darwin services.net-merge. Allows exactly the tray and
      # crash-cleanup commands needed for net-merge's macOS privilege model.
      ${cfg.user} ALL=(root) NOPASSWD: ${cfg.rootCopyPath} tray, ${cfg.rootCopyPath} cleanup
    '';

    # extraActivation runs before /etc and launchd activation in nix-darwin,
    # so the root copy exists before the user agent can first start.
    system.activationScripts.extraActivation.text = lib.mkAfter ''
      echo "activating net-merge root-owned binary"
      ${install-root-copy}
    '';

    launchd.user.agents.net-merge = lib.mkIf cfg.autostart {
      serviceConfig = {
        Label = label;
        ProgramArguments = [
          "/usr/bin/sudo"
          "-n"
          cfg.rootCopyPath
          "tray"
        ];
        RunAtLoad = true;
        KeepAlive = {
          SuccessfulExit = false;
        };
        ThrottleInterval = 30;
        StandardOutPath = "/Users/${cfg.user}/Library/Logs/net-merge.log";
        StandardErrorPath = "/Users/${cfg.user}/Library/Logs/net-merge.log";
      };
    };
  };
}
