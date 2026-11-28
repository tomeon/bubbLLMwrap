{
  lib,
  testers,
  writers,
  pkgs,
  evalSandbox,
  bubbllmwrap,
}: let
  allowedHost = "allowed.host";
  blockedHost = "blocked.host";

  # Exits 0 if TIOCSTI is refused with EPERM, 1 if it succeeds. Run under
  # `script` so the probe has a controlling terminal; otherwise TIOCSTI fails
  # with ENOTTY whether or not it is filtered.
  tiocstiProbe = writers.writePython3 "tiocsti-probe" {} ''
    import errno
    import fcntl
    import sys
    import termios

    try:
        fcntl.ioctl(0, termios.TIOCSTI, b"#")
    except OSError as e:
        sys.exit(0 if e.errno == errno.EPERM else 2)
    sys.exit(1)
  '';

  # Create test environments containing a fake LLM that performs testing
  # assertions.
  envs = lib.flip lib.mapAttrs bubbllmwrap.environments (_: config:
    config.extend (env: {
      hooks = {
        pre = ''
          echo 1>&2 '# PHASE: pre'
          ${pkgs.procps}/bin/ps 1>&2
        '';

        enter = ''
          echo 1>&2 '# PHASE: enter'
          ${pkgs.procps}/bin/ps 1>&2
        '';

        exit = ''
          echo 1>&2 '# PHASE: exit'
          cat "''${SANDBOX_S6_LOG_DIR}/current" 1>&2
        '';

        post = ''
          echo 1>&2 '# PHASE: post'
          cat "''${SANDBOX_S6_LOG_DIR}/current" 1>&2
        '';
      };

      packages = with pkgs; [curl];

      # The host directory is created by testScript; its name contains a space.
      filesystem.mounts = {
        # Shorthand string, which is shell syntax: quoted to keep the space.
        test-shorthand = ''"/tmp/bubbllmwrap mount test"'';
        # Expanded by the shell on the host.
        test-expanded = {
          source = ''"''${TMPDIR:-/tmp}/bubbllmwrap mount test"'';
          target = "/srv/expanded";
        };
        # `quote = true`: passed literally, so no quotes needed.
        test-literal = {
          source = {
            value = "/tmp/bubbllmwrap mount test";
            quote = true;
          };
          target = "/srv/literal";
        };
        test-disabled = {
          source = "/etc/hostname";
          target = "/srv/should-not-exist";
          enable = false;
        };
        test-tmpfs = {
          type = "tmpfs";
          target = "/srv/scratch";
        };
      };

      bwrap = {
        # A list is shorthand for `args`; `option` defaults to the label.
        hostname = ["bubbllmwrap-test"];

        # A modifier, emitted immediately before its option.
        test-private-dir = {
          option = "dir";
          args = ["/srv/private"];
          prefix.perms = [["0700"]];
        };

        # Ordered by `after`, against label order: without it, the tmpfs
        # would come second and hide the bind.
        test-a-inner = {
          option = "ro-bind";
          args = [''"/tmp/bubbllmwrap mount test/file"'' "/srv/layered/file"];
          after = ["test-z-outer"];
        };
        test-z-outer = {
          option = "tmpfs";
          args = ["/srv/layered"];
        };

        # After the project bind, or the project would hide it. testScript
        # creates the file in each project.
        test-project-mask = {
          option = "ro-bind";
          args = ["/dev/null" ''"$project_dir/masked.txt"''];
          after = ["@project"];
          before = ["@vcs-deny"];
        };

        test-overlay = {
          option = "tmp-overlay";
          args = ["/srv/overlay"];
          prefix.overlay-src = [[''"/tmp/bubbllmwrap mount test"'']];
        };
      };

      env = {
        TEST_VAR_SIMPLE = "simple-value";
        TEST_VAR_WITH_SPACE = {
          value = "value with spaces";
          quote = true;
        };
        TEST_VAR_NUMERIC = "42";
        # `quote = true`: none of this may be expanded.
        TEST_VAR_LITERAL = {
          value = ''$HOME ~ * "quoted" $(false)'';
          quote = true;
        };
        # Plain values are shell syntax, expanded on the host.
        TEST_VAR_EXPANDED = ''"$HOME/expanded"'';
      };

      llm = {
        package =
          lib.mkForce
          (writers.writeBashBin env.config.name {
              makeWrapperArgs = [
                "--prefix"
                "PATH"
                ":"
                (lib.makeBinPath [pkgs.util-linux])
              ];
            } ''
              set -euo pipefail

              # Lets the test check exit-status propagation without running
              # the assertions below. Runtime arguments follow the profile's
              # `llm.args`, so search all of them.
              for ((i = 1; i < $#; i++)); do
                if [[ "''${!i}" == --exit-with ]]; then
                  j=$((i + 1))
                  exit "''${!j}"
                fi
              done

              script="''${BASH_SOURCE[0]}"
              script_name="''${script##*/}"

              declare -g rc=0

              err() {
                declare -g rc=1
                printf 1>&2 -- '%s: error: %s\n' "$script_name" "$*"
              }

              ${lib.concatMapStringsSep "\n" (var: ''
                if ! [[ -v ${var.name} ]]; then
                  err "${var.name} is not defined"
                ${lib.optionalString var.quote ''
                  elif [[ "''$${var.name}" != ${var} ]]; then
                    err "${var.name} is set to ''$${var.name}, not expected value "${var}
                ''}
                fi
              '') (builtins.attrValues env.config.env)}

              ${lib.concatMapStringsSep "\n" (p:
                lib.optionalString (p ? meta.mainProgram) ''
                  if ! type -P ${p.meta.mainProgram}; then
                    err "package "${lib.escapeShellArg (lib.getName p)}" is not installed in this environment"
                  fi
                '')
              env.config.packages}

              if [[ "''${TEST_VAR_EXPANDED-}" != "$HOME/expanded" ]]; then
                err "TEST_VAR_EXPANDED was not expanded: ''${TEST_VAR_EXPANDED-<unset>}"
              fi

              ${lib.optionalString (lib.elem "TERM" env.config.envPassthrough) ''
                if [[ "''${TERM-}" != bubbllmwrap-test ]]; then
                  err "TERM was not passed through: ''${TERM-<unset>}"
                fi
              ''}

              if [[ "$(cat '/tmp/bubbllmwrap mount test/file' 2>/dev/null)" != mounted ]]; then
                err "shorthand mount (a path with a space) is missing"
              fi

              if touch '/tmp/bubbllmwrap mount test/new' 2>/dev/null; then
                err "shorthand mount is writable; it should be read-only"
              fi

              for dir in /srv/expanded /srv/literal; do
                if [[ "$(cat "$dir/file" 2>/dev/null)" != mounted ]]; then
                  err "mount at $dir is missing"
                fi
              done

              if [[ -e /srv/should-not-exist ]]; then
                err "a disabled mount was set up"
              fi

              if ! touch /srv/scratch/probe 2>/dev/null; then
                err "tmpfs mount is missing or not writable"
              fi

              if [[ "$(< /proc/sys/kernel/hostname)" != bubbllmwrap-test ]]; then
                err "bwrap.hostname was not applied"
              fi

              if [[ "$(stat -c %a /srv/private 2>/dev/null)" != 700 ]]; then
                err "bwrap.test-private-dir: /srv/private is missing or its mode is not 700"
              fi

              if [[ "$(cat /srv/layered/file 2>/dev/null)" != mounted ]]; then
                err "bwrap.test-a-inner is missing: entries were not ordered by \`after'"
              fi

              if ! [[ -e ./masked.txt ]] || [[ -s ./masked.txt ]]; then
                err "bwrap.test-project-mask did not mask ./masked.txt"
              fi

              if [[ "$(cat /srv/overlay/file 2>/dev/null)" != mounted ]]; then
                err "bwrap.test-overlay: the overlay source is not visible"
              elif ! echo written > /srv/overlay/new; then
                err "bwrap.test-overlay: the overlay is not writable"
              fi

              if (cd /nope) &>/dev/null; then
                err "changing directory to forbidden path /nope is possible but should not be"
              fi

              ${lib.optionalString env.config.filesystem.denyVcsMetadata ''
                if touch .git/hooks/planted 2>/dev/null; then
                  err "able to write to .git/hooks, which should be read-only"
                fi
              ''}

              ${lib.concatMapStrings (dir: ''
                target=${lib.escapeShellArg dir.target}
                # shellcheck disable=SC2088
                if [[ $target == '~/'* ]]; then
                  target="$HOME/''${target#'~/'}"
                fi
                if ! touch "$target/.probe"; then
                  err "state directory $target is not writable"
                fi
              '') (lib.filter (dir: dir.enable) (lib.attrValues env.config.filesystem.stateDirs))}

              ${lib.optionalString env.config.seccomp.denyTerminalInjection ''
                if ! script -qec ${tiocstiProbe} /dev/null </dev/null >/dev/null; then
                  err "TIOCSTI was not refused with EPERM"
                fi
              ''}

              curl_with_http_code() {
                curl -o /dev/null --retry 2 -f -S -s -L -m 5 -w '%{http_code}' "$@"
              }

              if ! http_code="$(curl_with_http_code http://${allowedHost})"; then
                err "unable to reach allowed host \`${allowedHost}'"
              elif [[ "$http_code" != 200 ]]; then
                err "got unexpected HTTP code for allowed host: ''${http_code}"
              fi

              if http_code="$(curl_with_http_code http://${blockedHost})"; then
                err "able to reach blocked host \`${blockedHost}'"
              elif [[ "$http_code" != 403 ]] && [[ "$http_code" != 502 ]]; then
                err "got unexpected HTTP code for blocked host: ''${http_code}"
              fi

              for lc in http{,s}_proxy; do
                uc="''${lc^^}"
                for var in "$lc" "$uc"; do
                  if ! [[ -v "$var" ]]; then
                    err "variable ''${var} is not defined"
                  fi
                done
              done

              if [[ -f ./test.txt ]]; then
                if test_content="$(< ./test.txt)"; then
                  if [[ "$test_content" != 'test content' ]]; then
                    err "file ./test.txt contained unexpected content: ''${test_content}"
                  fi
                else
                  err "file ./test.txt could not be read"
                fi
              else
                err "file ./test.txt does not exist"
              fi

              exit "$rc"
            '');
        args = [];
      };

      proxy = {
        enable = true;
        allowList = lib.mkForce [allowedHost];
      };
    }));

  firstScript = lib.getExe (lib.head (builtins.attrValues envs)).script;
in
  testers.nixosTest {
    name = "sandbox";

    nodes = {
      machine = {
        services.nginx = {
          enable = true;
          virtualHosts =
            lib.genAttrs [
              allowedHost
              blockedHost
            ] (lib.const {
              locations."/".return = "200 'OK'";
            });
        };

        networking.extraHosts = ''
          127.0.0.1 ${allowedHost} ${blockedHost}
        '';

        # An unprivileged user, to exercise rootless bubblewrap and the
        # runtime-directory fallback (no /run/user/<uid> without a login).
        users.users.alice.isNormalUser = true;

        virtualisation.memorySize = 2048;
      };
    };

    testScript = ''
      start_all()

      machine.wait_for_unit("multi-user.target")
      machine.wait_for_unit("nginx.service")

      machine.wait_until_succeeds("curl -f -s -S -L -m 5 http://${allowedHost}/")
      machine.wait_until_succeeds("curl -f -s -S -L -m 5 http://${blockedHost}/")

      # Create test project
      machine.succeed("mkdir -p '/tmp/bubbllmwrap mount test' && echo mounted > '/tmp/bubbllmwrap mount test/file'")
      machine.succeed("mkdir -p /tmp/test-project/.git/hooks")
      machine.succeed("echo 'test content' > /tmp/test-project/test.txt")
      machine.succeed("echo secret > /tmp/test-project/masked.txt")

      # Test 1: Sandbox runs successfully
      ${lib.concatMapStringsSep "\n" (env: ''
        machine.succeed("cd /tmp/test-project && TERM=bubbllmwrap-test ${lib.getExe env.script}")
      '') (builtins.attrValues envs)}

      # Test 2: As an unprivileged user without a login session
      machine.succeed("runuser -u alice -- mkdir -p /home/alice/test-project/.git/hooks")
      machine.succeed("runuser -u alice -- sh -c 'echo test content > /home/alice/test-project/test.txt'")
      machine.succeed("runuser -u alice -- sh -c 'echo secret > /home/alice/test-project/masked.txt'")
      machine.succeed("runuser -u alice -- env -C /home/alice/test-project TERM=bubbllmwrap-test ${firstScript}")

      # The masking bind did not write through to the host
      machine.succeed("grep -qx secret /tmp/test-project/masked.txt && grep -qx secret /home/alice/test-project/masked.txt")

      # Test 3: The CLI's exit status survives the exit hook, which still runs
      machine.succeed(
        "cd /tmp/test-project; ${firstScript} -- -- --exit-with 3 2>/tmp/exit.log; rc=$?; "
        "test $rc -eq 3 && grep -q 'PHASE: exit' /tmp/exit.log"
      )

      # Test 4: A symlinked .git inside the project is refused
      machine.succeed("mkdir -p /tmp/symlink-project/realgit/hooks && ln -s realgit /tmp/symlink-project/.git")
      machine.succeed(
        "cd /tmp/symlink-project; ! ${firstScript} 2>/tmp/symlink.log; "
        "grep -q 'refusing to start' /tmp/symlink.log"
      )
    '';
  }
