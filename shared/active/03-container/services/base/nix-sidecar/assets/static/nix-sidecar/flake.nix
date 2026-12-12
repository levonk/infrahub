{
  description = "A flake for nix-sidecar development environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-23.11";
    # Pin vulnix to a nixpkgs revision containing 1.12.5. The scanner needs
    # the missing-deriver closure fixes from the 1.12.4+ line.
    vulnixpkgs.url = "github:NixOS/nixpkgs/76bb45b14bcc7d50fb937313f06ed1cd047d343e";
  };

  outputs = { self, nixpkgs, vulnixpkgs }: {
    # Concrete scanner package used by the Docker image build. Keeping this as
    # a package output lets the image bake vulnix into the bootstrap /nix
    # archive instead of evaluating/downloading it at every scheduled scan.
    packages.x86_64-linux.vulnix = vulnixpkgs.legacyPackages.x86_64-linux.vulnix;

    devShell.x86_64-linux =
      let
        pkgs = import nixpkgs {
          system = "x86_64-linux";
          # Add binary cache for faster downloads
          config = {
            allowUnfree = false;
            substituters = [
              "https://cache.nixos.org"
              "https://nix-community.cachix.org"
            ];
            trusted-public-keys = [
              "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
              "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CXHQrkxhLww6X236k="
            ];
          };
        };
      in
      pkgs.mkShell {
        packages = with pkgs; [
          shadow
          gosu
          busybox
          supercronic
          cacert
        ];

        shellHook = ''
          echo "Entering nix-sidecar development environment"

          # Configure trusted users dynamically for Nix builds
          if [ -f /etc/nix/nix.conf ]; then
            # Build trusted-users list - use basic approach without external commands
            TRUSTED_USERS="root"

            # Add common container users that might be used
            for user in cuser devuser debuser nixuser; do
              # Check if user exists by trying to get their ID
              if id "$user" >/dev/null 2>&1; then
                TRUSTED_USERS="$TRUSTED_USERS $user"
              fi
            done

            # Add current USERNAME if it exists and isn't already included
            if [ -n "$USERNAME" ] && id "$USERNAME" >/dev/null 2>&1; then
              # Simple check if USERNAME is already in TRUSTED_USERS
              case " $TRUSTED_USERS " in
                *" $USERNAME "*)
                  # USERNAME already included
                  ;;
                *)
                  TRUSTED_USERS="$TRUSTED_USERS $USERNAME"
                  ;;
              esac
            fi

            # Set NIX_CONFIG environment variable for this nix develop session
            export NIX_CONFIG="trusted-users = $TRUSTED_USERS"
            echo "✅ Configured trusted-users in nix develop: $TRUSTED_USERS"
          else
            echo "❌ nix.conf not found"
          fi
        '';
      };

    # Provide default package for compatibility
    defaultPackage.x86_64-linux =
      let
        pkgs = import nixpkgs {
          system = "x86_64-linux";
          # Add binary cache for faster downloads
          config = {
            allowUnfree = false;
            substituters = [
              "https://cache.nixos.org"
              "https://nix-community.cachix.org"
            ];
            trusted-public-keys = [
              "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
              "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CXHQrkxhLww6X236k="
            ];
          };
        };
      in
      pkgs.mkShell {
        packages = with pkgs; [
          shadow
          gosu
          busybox
          supercronic
          cacert
        ];

        shellHook = ''
          echo "Entering nix-sidecar development environment"

          # Configure trusted users dynamically for Nix builds
          if [ -f /etc/nix/nix.conf ]; then
            # Build trusted-users list - use basic approach without external commands
            TRUSTED_USERS="root"

            # Add common container users that might be used
            for user in cuser devuser debuser nixuser; do
              # Check if user exists by trying to get their ID
              if id "$user" >/dev/null 2>&1; then
                TRUSTED_USERS="$TRUSTED_USERS $user"
              fi
            done

            # Add current USERNAME if it exists and isn't already included
            if [ -n "$USERNAME" ] && id "$USERNAME" >/dev/null 2>&1; then
              # Simple check if USERNAME is already in TRUSTED_USERS
              case " $TRUSTED_USERS " in
                *" $USERNAME "*)
                  # USERNAME already included
                  ;;
                *)
                  TRUSTED_USERS="$TRUSTED_USERS $USERNAME"
                  ;;
              esac
            fi

            # Set NIX_CONFIG environment variable for this nix develop session
            export NIX_CONFIG="trusted-users = $TRUSTED_USERS"
            echo "✅ Configured trusted-users in nix develop: $TRUSTED_USERS"
          else
            echo "❌ nix.conf not found"
          fi
        '';
      };

    # Default app for running the shell
    apps.x86_64-linux.default = {
      type = "app";
      program = "${nixpkgs.legacyPackages.x86_64-linux.bash}/bin/bash";
    };
  };
}
