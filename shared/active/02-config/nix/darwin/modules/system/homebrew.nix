# Homebrew module (FR-5)
#
# Single source of truth for Homebrew-managed packages.
# Packages available in nixpkgs are installed via environment.systemPackages
# in the fleet module (FR-5) and are NOT duplicated here.
#
# Deduplication rules (ADR-202607070001 supplement):
#   - If a package is in environment.systemPackages, it must NOT be in
#     homebrew.brews or homebrew.casks.
#   - GUI apps available in nixpkgs (raycast, brave, espanso, cmux,
#     bitwarden-desktop, orbstack, firefox-devedition-bin, vscode-insiders)
#     are in the fleet module, NOT here. rustdesk is listed in nixpkgs but
#     marks darwin as badPlatforms; it is deliberately not a cask because the
#     rustdesk-client Ansible role installs a checksummed upstream DMG pin.
#     discord is
#     also listed in nixpkgs but its darwin derivation breaks the app's
#     sealed-resources signature (see below), so it is a cask too.
#     vesktop is in nixpkgs but stays a cask because the app self-updates
#     (auto_updates), beating nixpkgs-unstable rebuild latency.
#   - Casks listed here are apps NOT available in nixpkgs or that are better
#     managed as casks (e.g., Docker Desktop requires cask-only install).
#   - firefox (stable) and visual-studio-code (stable) are kept as casks
#     because the nix versions are firefox-devedition-bin and vscode-insiders
#     respectively — these are DIFFERENT products, not duplicates.
#
# onActivation.cleanup = "none" is the safe default:
#   - "none": ensures listed packages are installed; does NOT remove extras.
#   - "uninstall": removes casks/formulae not in the list (keeps app data).
#   - "zap": removes casks/formulae not in the list AND all associated files.
# Switch to "uninstall" or "zap" after verifying the lists are complete.
{ pkgs, lib, config, ... }:
let
  # Third-party taps (non-homebrew/*) that need explicit `brew trust`
  # before `brew bundle` can install their casks/formulae.
  # Homebrew 4.x introduced tap-trust as a security feature; taps declared
  # in nix-darwin config are the trust decision, but Homebrew's interactive
  # trust prompt blocks `brew bundle` until `brew trust` is run per-user.
  thirdPartyTaps = [
    "deskflow/tap"
    "stablyai/orca"
  ];
in {
  homebrew = {
    enable = true;
    onActivation.cleanup = "none"; # Safe: won't remove existing packages
    onActivation.autoUpdate = true;
    onActivation.upgrade = true;

    # Only third-party taps — homebrew/bundle and homebrew/services were
    # deprecated by Homebrew (taps are now empty, contents migrated to core).
    taps = thirdPartyTaps;

    # CLI tools managed by Homebrew.
    # Excludes: git, zsh (in environment.systemPackages via nix).
    # Includes: tools not yet migrated to nix or that are better as brew
    # formulae (e.g., python@3.14 for broader compatibility, chezmoi and
    # direnv needed before nix-darwin is available during bootstrap).
    brews = [
      # Build / runtime
      "act"
      "deno"
      "python@3.14"

      # Shell / terminal utilities
      "bat"
      "direnv"
      "fd"
      "fzf"
      "htop"
      "jq"
      "just"
      "mosh"
      "ripgrep"
      "sshpass"
      "tmux"
      "zoxide"

      # Editors / development
      "neovim"
      "tree-sitter"
      "universal-ctags"

      # Network / download
      "wget"
      "yt-dlp"

      # Dotfiles / config management (needed during bootstrap, before nix-darwin)
      "chezmoi"

      # Crypto / TLS
      "openssl@3"
    ];

    # GUI apps managed by Homebrew casks.
    # Excludes apps already in environment.systemPackages via nix:
    #   bitwarden-desktop, orbstack (in fleet module)
    casks = [
      # Communication. discord moved back to cask: the nixpkgs darwin
      # derivation stages host-update modules into
      # Contents/Resources/modules/ post-signature, invalidating the
      # sealed-resources seal. macOS 26 Gatekeeper reports the app as
      # "damaged and can't be opened". The cask installs Discord's
      # official signed+notarized dmg.
      "discord"
      # vesktop is in nixpkgs but kept as a cask: the app self-updates
      # (cask is auto_updates), so brew tracks upstream releases more
      # timely than nixpkgs-unstable rebuilds + darwin-rebuild switches.
      "vesktop"
      # Browsers. Dev Edition moved back to cask: the nixpkgs-darwin wrapper
      # sets MOZ_APP_LAUNCHER/MOZ_LEGACY_PROFILES which breaks profile
      # creation on GUI launch ("no such profile exists") — upstream issue.
      "firefox"
      "firefox@developer-edition"
      "google-chrome"
      "microsoft-edge"

      # Development tools (vscode stable — Insiders is in nix; NOT a duplicate)
      "visual-studio-code"
      # Windsurf was renamed to devin-desktop after the Cognition
      # acquisition; brew resolves the old token via a rename shim today.
      "devin-desktop"
      "devin-cli"
      # Orca ADE for parallel coding agents — tap-only cask, not in nixpkgs.
      # Fully-qualified name required: bare "orca" collides with the disabled
      # plotly/orca cask in homebrew/cask.
      "stablyai/orca/orca"

      # Terminal / KVM / remote desktop / URL routing
      "iterm2"
      "deskflow"
      # rustdesk intentionally excluded: nixpkgs marks darwin badPlatforms,
      # and brew cannot pin cask versions. The rustdesk-client Ansible role
      # installs a checksummed upstream DMG so emergency regression pins do
      # not get undone by homebrew.onActivation.upgrade.
      # Moonlight game-streaming client (for the Sunshine host on
      # dtop202311). nixpkgs moonlight-qt does build on darwin, but only on
      # aarch64 — nixpkgs 26.11 dropped x86_64-darwin, so the fleet's Intel
      # Macs could never get it from the nix path and the two arches would
      # diverge. The cask ships the vendor's signed universal DMG — one
      # artifact for both arches.
      "moonlight"
      # finicky intentionally excluded: it self-updates via Sparkle, so the
      # installed app runs ahead of the cask and `brew bundle` fails trying
      # to adopt the newer /Applications/Finicky.app. Left self-managed.

      # Containers — OrbStack is the fleet runtime (nix pkg via fleet
      # module's infra.fleet.containerRuntime). Docker Desktop intentionally
      # removed: redundant with OrbStack and can't brew-upgrade in place.

      # Notes / productivity
      "obsidian"

      # Voice dictation — GPLv3, on-device models, no cloud/API key needed.
      # Universal binary (x86_64+arm64), macOS 15+ (all fleet hosts qualify).
      # Local models (Fluid Speech/Parakeet/Nemotron/Qwen3) are Apple
      # Silicon-only — Intel hosts fall back to local Whisper dictation.
      "fluidvoice"

      # Network tunneling
      "ngrok"
    ]
    # OpenCore Legacy Patcher — only on x86_64-darwin (unsupported Intel Macs).
    # Apple Silicon Macs are supported by Apple and must NOT get OCLP.
    # The cask installs the OpenCore-Patcher.pkg GUI app; it does not patch
    # the boot state on its own (Build & Patch is run separately by the user).
    # See https://dortania.github.io/OpenCore-Legacy-Patcher/
    ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "opencore-patcher";
  };

  # Trust third-party taps before `brew bundle` runs.
  # nix-darwin activation scripts run in alphabetical order by key;
  # "brew-trust-taps" (b) runs before "homebrew" (h).
  # This bridges the gap between declarative tap declaration (homebrew.taps)
  # and Homebrew 4.x's interactive tap-trust requirement.
  system.activationScripts.brew-trust-taps.text = let
    primaryUser = config.system.primaryUser or "root";
    # Absolute brew path — /opt/homebrew/bin is not on the activation PATH
    # on Apple Silicon, so a bare `brew` silently no-ops via `|| true`.
    brewBin = if pkgs.stdenv.hostPlatform.isAarch64 then "/opt/homebrew/bin/brew" else "/usr/local/bin/brew";
    trustCommands = map (tap: "  /usr/bin/sudo -u ${primaryUser} -H ${brewBin} trust ${tap} 2>/dev/null || true") thirdPartyTaps;
  in ''
    # Trust third-party Homebrew taps before brew bundle runs.
    # Homebrew 4.x requires explicit `brew trust` for non-homebrew/* taps.
    # The taps are declared in homebrew.taps above — this is the trust step.
    ${builtins.concatStringsSep "\n" trustCommands}
  '';
}
