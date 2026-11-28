# Evaluation-only tests for the ordering of `environments.<name>.bwrap`
# entries (`nix/lib/bwrap-entries.nix`). The derivation fails, listing the
# failing tests, if any test fails.
{
  lib,
  runCommand,
}: let
  bwrapLib = import ../lib/bwrap-entries.nix {inherit lib;};

  entry = attrs:
    {
      enable = true;
      args = [];
      prefix = {};
      after = bwrapLib.defaultAfter;
      before = bwrapLib.defaultBefore;
    }
    // attrs;

  order = entries:
    bwrapLib.order {
      where = "test";
      inherit entries;
    };

  # Non-empty gaps, as lists of rendered entries.
  gapsOf = entries:
    lib.filterAttrs (_: words: words != [])
    (lib.mapAttrs (_: map (e: e.words)) (order entries).gaps);

  fails = expr: !(builtins.tryEval (builtins.deepSeq expr expr)).success;

  failures = lib.runTests {
    testDefaultGapAndLabelOrder = {
      expr = gapsOf {
        b = entry {
          option = "dir";
          args = ["/b"];
        };
        a = entry {
          option = "dir";
          args = ["/a"];
        };
      };
      expected.args = ["--dir /a" "--dir /b"];
    };

    testZeroArguments = {
      expr = gapsOf {x = entry {option = "unshare-net";};};
      expected.args = ["--unshare-net"];
    };

    testAfterEntry = {
      expr = gapsOf {
        a-inner = entry {
          option = "ro-bind";
          args = ["/src" "/outer/inner"];
          after = ["z-outer"];
        };
        z-outer = entry {
          option = "tmpfs";
          args = ["/outer"];
        };
      };
      expected.args = ["--tmpfs /outer" "--ro-bind /src /outer/inner"];
    };

    testBeforeEntry = {
      expr = gapsOf {
        a = entry {
          option = "dir";
          args = ["/a"];
        };
        b = entry {
          option = "dir";
          args = ["/b"];
          before = ["@mounts" "a"];
        };
      };
      expected.args = ["--dir /b" "--dir /a"];
    };

    testStages = {
      expr = gapsOf {
        first = entry {
          option = "args";
          args = ["3"];
          after = [];
          before = ["@base"];
        };
        masked = entry {
          option = "ro-bind";
          args = ["/dev/null" ''"$project_dir/.env"''];
          after = ["@project"];
          before = ["@vcs-deny"];
        };
        last = entry {
          option = "setenv";
          args = ["A" "b"];
          after = ["@runtime"];
          before = [];
        };
      };
      expected = {
        start = ["--args 3"];
        project = [''--ro-bind /dev/null "$project_dir/.env"''];
        runtime = ["--setenv A b"];
      };
    };

    testPrefix = {
      expr = gapsOf {
        scratch = entry {
          option = "tmpfs";
          args = ["/scratch"];
          prefix = {
            size = [["1048576"]];
            perms = [["0700"]];
          };
        };
        usr = entry {
          option = "tmp-overlay";
          args = ["/usr"];
          prefix.overlay-src = [["/usr"] ["/opt/extra"]];
        };
      };
      expected.args = [
        "--perms 0700 --size 1048576 --tmpfs /scratch"
        "--overlay-src /usr --overlay-src /opt/extra --tmp-overlay /usr"
      ];
    };

    testArgsAreShellWords = {
      expr = gapsOf {
        x = entry {
          option = "setenv";
          args = [
            "LITERAL"
            {
              __toString = _: "'a b'";
            }
          ];
        };
      };
      expected.args = ["--setenv LITERAL 'a b'"];
    };

    testDisabledEntryIsDroppedButReferenceable = {
      expr = gapsOf {
        a = entry {
          option = "dir";
          args = ["/a"];
          after = ["b"];
        };
        b = entry {
          enable = false;
          option = "dir";
          args = ["/b"];
        };
      };
      expected.args = ["--dir /a"];
    };

    testUnknownReference = {
      expr = fails (order {a = entry {after = ["@args" "nope"];};});
      expected = true;
    };

    testUnknownStage = {
      expr = fails (order {a = entry {before = ["@nope"];};});
      expected = true;
    };

    testCycle = {
      expr = fails (order {
        a = entry {after = ["b"];};
        b = entry {after = ["a"];};
      });
      expected = true;
    };

    testCycleWithStageDefaults = {
      # `after = [ "@project" ]` alone keeps the default `before`.
      expr = fails (order {a = entry {after = ["@project"];};});
      expected = true;
    };

    testReservedLabel = {
      expr = fails (order {"@mine" = entry {option = "dir";};});
      expected = true;
    };

    testBadPrefixOption = {
      expr = fails (order {
        a = entry {
          option = "dir";
          prefix."--perms" = [["0700"]];
        };
      });
      expected = true;
    };

    testHelpInPrefix = {
      expr = fails (order {
        a = entry {
          option = "dir";
          prefix.help = [[]];
        };
      });
      expected = true;
    };

    testAllowedOptions = {
      expr = map bwrapLib.isAllowedOption ["ro-bind-try" "help" "version" "--dir" "" "a=b"];
      expected = [true false false false false false];
    };

    testMismatches = {
      expr =
        (order {
          a = entry {
            option = "bind";
            args = ["/a" "/a"];
            prefix.perms = [["0700"]];
          };
          b = entry {
            option = "bind";
            args = ["/b"];
          };
          c = entry {
            option = "dir";
            args = ["/c"];
            prefix.perms = [["0700" "extra"]];
          };
          d = entry {
            enable = false;
            option = "dir";
            args = [];
          };
        }).mismatches;
      expected = {
        bind = {
          a = [2];
          b = [1];
        };
        perms = {
          a = [1];
          c = [2];
        };
      };
    };

    testMismatchWarnings = {
      expr = bwrapLib.mismatchWarnings "test" {
        bind = {
          a = [2];
          b = [1];
        };
      };
      expected = ["test: `--bind` is given different numbers of arguments: `a` (2), `b` (1)."];
    };
  };
in
  runCommand "bubbllmwrap-bwrap-entries-check" {
    failures = builtins.toJSON failures;
    passAsFile = ["failures"];
  } ''
    if [ "$(cat "$failuresPath")" != '[]' ]; then
      printf 1>&2 -- 'Failing tests:\n%s\n' "$(cat "$failuresPath")"
      exit 1
    fi
    touch "$out"
  ''
