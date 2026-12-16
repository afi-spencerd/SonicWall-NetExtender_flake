# The /bin/bash link has to survive nixpkgs turning /bin into a symlink to
# usr/bin. That migration (the `binsh` activation snippet) fails if the old /bin
# directory holds anything besides `sh`, which our link used to be.
#
# Runs against whatever nixpkgs the flake is evaluated with. On one with the
# usr/bin symlink it also rebuilds the two states earlier versions of this
# module left hosts in, and checks that a switch recovers from each. On an older
# one it only checks that the link is there and a switch still succeeds.
{ module }:
{
  name = "netextender-bin-bash";

  nodes.machine = {
    imports = [ module ];
    services.netextender.enable = true;
    # Test nodes leave switch-to-configuration out unless asked for it.
    system.switch.enable = true;
  };

  testScript = ''
    machine.wait_for_unit("multi-user.target")

    usr_merged = machine.succeed("if [ -L /bin ]; then echo yes; fi").strip() == "yes"


    def switch():
        # `test` activates without touching the bootloader, which is what a
        # failed `binsh` snippet makes nixos-rebuild/nh refuse to do.
        out = machine.succeed("/run/current-system/bin/switch-to-configuration test 2>&1")
        assert "Activation script snippet" not in out, out


    def assert_settled():
        machine.succeed("[ -L /bin/bash ] && /bin/bash -c true")
        machine.succeed("case $(readlink -f /bin/bash) in /nix/store/*/bin/bash) ;; *) exit 1 ;; esac")
        if usr_merged:
            machine.succeed('[ "$(readlink /bin)" = usr/bin ]')
            machine.fail("[ -e /.bin.tmp ] || [ -L /.bin.tmp ]")
        else:
            machine.succeed("[ -d /bin ] && [ ! -L /bin ]")


    with subtest("clean state"):
        assert_settled()
        switch()
        assert_settled()

    if usr_merged:
        bash = machine.succeed("readlink /usr/bin/bash").strip()
        sh = machine.succeed("readlink /usr/bin/sh").strip()

        with subtest("unmigrated: a plain /bin holding sh and the old bash link"):
            machine.succeed(
                "rm /bin /usr/bin/bash /usr/bin/sh"
                " && mkdir -m 0755 /bin"
                f" && ln -s {sh} /bin/sh"
                f" && ln -s {bash} /bin/bash"
            )
            switch()
            assert_settled()

        with subtest("half migrated: the old /bin left behind at /.bin.tmp"):
            machine.succeed(
                "mkdir -m 0755 /.bin.tmp"
                f" && ln -s {bash} /.bin.tmp/bash"
                " && ln -s usr/bin /.bin.tmp/bin"
            )
            switch()
            assert_settled()

        with subtest("half migrated, with something foreign in /.bin.tmp"):
            # Not ours to delete: the switch still fails, but the message says
            # why, and the foreign file is left where it was.
            machine.succeed(
                "mkdir -m 0755 /.bin.tmp"
                " && touch /.bin.tmp/foreign"
                f" && ln -s {bash} /.bin.tmp/bash"
            )
            out = machine.fail("/run/current-system/bin/switch-to-configuration test 2>&1")
            assert "/.bin.tmp still holds files" in out, out
            machine.succeed("[ -e /.bin.tmp/foreign ]")
            machine.succeed("rm -r /.bin.tmp")
            switch()
            assert_settled()
  '';
}
