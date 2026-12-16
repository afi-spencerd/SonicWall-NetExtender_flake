{
  description = "SonicWall NetExtender VPN client packaged for NixOS";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" ];

      flake.overlays.default = final: _prev: {
        sonicwall-netextender = final.callPackage ./nix/package.nix { };
      };

      flake.nixosModules.netextender = ./nix/module.nix;
      flake.nixosModules.default = ./nix/module.nix;

      perSystem =
        {
          system,
          pkgs,
          config,
          ...
        }:
        {
          # NetExtender is proprietary; evaluate nixpkgs with unfree allowed.
          _module.args.pkgs = import inputs.nixpkgs {
            inherit system;
            config.allowUnfree = true;
          };

          formatter = pkgs.nixfmt-tree;

          packages.netextender = pkgs.callPackage ./nix/package.nix { };
          packages.default = config.packages.netextender;

          # Cheap sanity check: fully evaluate a NixOS system that enables the
          # module, forcing the service unit + tmpfiles rules (and the package
          # reference) to resolve. Catches module regressions in `nix flake
          # check` without building a full system. The second configuration
          # exercises the split-DNS path, whose helper unit and resolvconf stub
          # only exist when it is on.
          checks.module-eval =
            let
              base = {
                nixpkgs.config.allowUnfree = true;
                # Evaluating a NixOS system demands a root filesystem and a
                # bootloader. Neither is ever built into a bootable system or
                # activated here -- the check only reads option values back out
                # -- so both are inert placeholders, and evaluation does no
                # block-device I/O whatever this says. A tmpfs root rather than
                # a /dev/... path, so nothing reads as a real disk.
                #
                # `boot.isContainer` would lift both requirements in one line,
                # but it also changes defaults (it turns on
                # networking.useHostResolvConf, which resolved then rejects),
                # and the point of this check is to evaluate what a normal host
                # would get.
                boot.loader.grub.enable = false;
                fileSystems."/" = {
                  device = "none";
                  fsType = "tmpfs";
                };
                system.stateVersion = "25.05";
              };

              # `config.assertions` is a list of { assertion, message }, and
              # reading it does not fail on its own: a violated one is just
              # `false` sitting in a list, which serialises happily. Only
              # building the system's toplevel normally turns that into an
              # error, and this check deliberately does not go that far, so
              # raise it here instead.
              checkAssertions =
                label: sys:
                let
                  failed = builtins.filter (a: !a.assertion) sys.config.assertions;
                in
                if failed == [ ] then
                  true
                else
                  throw "module-eval (${label}): ${
                    inputs.nixpkgs.lib.concatMapStringsSep " / " (a: a.message) failed
                  }";

              evalWith =
                module:
                inputs.nixpkgs.lib.nixosSystem {
                  inherit system;
                  modules = [
                    inputs.self.nixosModules.default
                    base
                    module
                  ];
                };

              plain = evalWith { services.netextender.enable = true; };

              splitDns = evalWith {
                services.netextender = {
                  enable = true;
                  splitDns = {
                    enable = true;
                    domains = [ "example.com" ];
                  };
                };
                services.resolved.enable = true;
              };

              connections = evalWith {
                services.netextender = {
                  enable = true;
                  defaultConnection = "work";
                  connections = {
                    work = {
                      server = "vpn.example.com:4433";
                      username = "admin";
                      domain = "example.com";
                    };
                    lab = {
                      server = "lab.example.com";
                      port = 4433;
                      protocol = "sslvpn";
                    };
                  };
                };
              };

              # Reading `assertions` is what makes a failed one abort the check
              # rather than evaluate to a quietly-ignored list.
              forced = builtins.toJSON {
                plain = {
                  inherit (plain.config.systemd.services.NEService) serviceConfig path;
                  inherit (plain.config.systemd.tmpfiles) rules;
                  assertions = checkAssertions "plain" plain;
                };
                splitDns = {
                  inherit (splitDns.config.systemd.services.netextender-split-dns)
                    serviceConfig
                    bindsTo
                    wantedBy
                    ;
                  resolvconf = splitDns.config.services.netextender.resolvconfPackage.outPath;
                  assertions = checkAssertions "splitDns" splitDns;
                };
                connections = {
                  inherit (connections.config.systemd.services.netextender-profiles)
                    serviceConfig
                    before
                    requiredBy
                    ;
                  inherit (connections.config.systemd.services.NEService) restartTriggers;
                  assertions = checkAssertions "connections" connections;
                };
              };
            in
            pkgs.runCommand "netextender-module-eval" { inherit forced; } ''
              printf '%s' "$forced" > "$out"
            '';

          # Boots a VM (needs KVM), so it is much slower than module-eval.
          # Covers the /bin/bash link across nixpkgs' /bin -> usr/bin move;
          # see the file for what each scenario rebuilds.
          checks.bin-bash = pkgs.testers.runNixOSTest (
            import ./nix/tests/bin-bash.nix { module = inputs.self.nixosModules.default; }
          );

          devShells.default = pkgs.mkShell {
            name = "sonicwall-netextender-dev";
            packages = with pkgs; [
              # VCS + commit hygiene
              jujutsu

              # Nix formatting / hashing helpers
              nixfmt
              nix-prefetch

              # Inspecting and patching the vendored ELF binaries
              patchelf
              file
              binutils # readelf, objdump
              curl
              gnutar
            ];
          };
        };
    };
}
