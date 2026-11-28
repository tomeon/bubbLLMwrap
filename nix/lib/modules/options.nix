{moduleWithSystem, ...}:
moduleWithSystem ({self', ...} @ perSystem: {
    config,
    lib,
    pkgs,
    ...
  } @ toplevel: let
    inherit (lib) mkOption types;

    bwrapLib = import ../bwrap-entries.nix {inherit lib;};

    extraTypes = lib.fix (final: let
      argModule = {
        options = {
          value = mkOption {
            type = types.str;
            description = ''
              The value of the argument.
            '';
          };

          quote = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether to shell-quote the value. When `false` (the default), the
              value is inserted into the launcher script as shell syntax, so
              `~` and `$VAR` expand on the host when the sandbox starts; quote
              anything that may contain spaces. Set it to `true` to pass the
              value literally.
            '';
          };

          __toString = mkOption {
            type = types.functionTo types.str;
            readOnly = true;
            internal = true;
            default = var:
              if var.quote
              then lib.escapeShellArg var.value
              else var.value;
          };
        };
      };

      coerceToArg = types.coercedTo types.str (value: {inherit value;});

      arg = coerceToArg (types.submodule argModule);

      var = coerceToArg (types.submodule [
        argModule
        ({name, ...}: {
          options = {
            name = mkOption {
              type = types.strMatching "^[a-zA-Z_][0-9a-zA-Z_]*$";
              default = name;
              readOnly = true;
              internal = true;
            };
          };
        })
      ]);

      # bwrap filesystem operations available to `filesystem.mounts`, with the
      # number of path arguments each takes.
      mountArity = {
        bind = 2;
        bind-try = 2;
        dev-bind = 2;
        dev-bind-try = 2;
        ro-bind = 2;
        ro-bind-try = 2;
        symlink = 2;
        dir = 1;
        remount-ro = 1;
        tmpfs = 1;
      };

      # Like `arg`, but also accepts a Nix path. Paths are converted with
      # `toString`, which does not copy them into the store (that would publish
      # e.g. a credential file).
      shellValue =
        types.coercedTo
        (types.either types.str types.path)
        (value: {value = toString value;})
        (types.submodule argModule);

      mountModule = {
        name,
        config,
        ...
      }: {
        options = {
          enable = mkOption {
            type = types.bool;
            default = true;
            example = false;
            description = ''
              Whether to set up this mount.
            '';
          };

          type = mkOption {
            type = types.enum (lib.attrNames mountArity);
            default = "ro-bind-try";
            description = ''
              The {command}`bwrap` option to use, without the leading `--`.
              `bind*` and `symlink` take a `source` and a `target`; `dir`,
              `remount-ro`, and `tmpfs` take only a `target`. The `-try`
              variants do nothing when the source doesn't exist.
            '';
          };

          source = mkOption {
            type = types.nullOr shellValue;
            default = null;
            example = "~/.cache/go-build";
            description = ''
              Host path to mount (for `symlink`, the link's contents). Required
              by the two-argument types; must be unset for the others.

              Like {option}`environments.<name>.args`, this is shell syntax,
              expanded on the host when the sandbox starts (`~`, `$VAR`,
              globs, and so on), unless `quote = true`. It must expand to one
              absolute path.
            '';
          };

          target = mkOption {
            type = shellValue;
            default =
              if config.source != null
              then {inherit (config.source) value quote;}
              else throw "filesystem.mounts.${name}: `${config.type}` needs a `target`";
            defaultText = lib.literalExpression "source";
            description = ''
              Path inside the sandbox. Shell syntax, like `source`; it must
              expand to one absolute path. Defaults to `source`.
            '';
          };
        };
      };

      bwrapOption =
        types.addCheck (types.strMatching bwrapLib.optionPattern) bwrapLib.isAllowedOption
        // {
          description = "bwrap option name, without leading dashes, other than help and version";
        };

      bwrapEntryModule = {name, ...}: {
        options = {
          enable = mkOption {
            type = types.bool;
            default = true;
            example = false;
            description = ''
              Whether to pass this entry to {command}`bwrap`. Other entries
              may still name a disabled entry in `after` or `before`; it then
              doesn't constrain them.
            '';
          };

          option = mkOption {
            type = bwrapOption;
            default = name;
            defaultText = lib.literalMD "the attribute name";
            example = "tmpfs";
            description = ''
              The {command}`bwrap` option, without the leading `--`.
            '';
          };

          args = mkOption {
            type = types.listOf arg;
            default = [];
            example = [''"$HOME/.cache"''];
            description = ''
              The option's arguments, any number of them, as shell syntax
              like {option}`environments.<name>.args` (expanded on the host
              when the sandbox starts, unless `quote = true`).
            '';
          };

          prefix = mkOption {
            type = types.attrsOf (types.listOf (types.listOf arg));
            default = {};
            example = lib.literalExpression ''
              {
                perms = [ [ "0700" ] ];
                size = [ [ "67108864" ] ];
              }
            '';
            description = ''
              Options to emit immediately before this one, as
              `<option> = [ [ <args> ] … ]`: each inner list is one
              invocation of `--<option>`. Options are emitted in
              attribute-name order, and each option's invocations in list
              order.

              This is for {command}`bwrap`'s modifiers, which apply to the
              option right after them: `--perms`, `--size`, and
              `--overlay-src`.
            '';
          };

          after = mkOption {
            type = types.listOf types.str;
            default = bwrapLib.defaultAfter;
            example = ["@project"];
            description = ''
              Labels of entries, or `@`-prefixed launcher stages, that this
              entry must come after.
            '';
          };

          before = mkOption {
            type = types.listOf types.str;
            default = bwrapLib.defaultBefore;
            example = ["@vcs-deny"];
            description = ''
              Labels of entries, or `@`-prefixed launcher stages, that this
              entry must come before.
            '';
          };
        };
      };
    in {
      args = types.listOf arg;
      env = types.attrsOf var;
      inherit mountArity shellValue;

      # A list is shorthand for `{ args = <list>; }`.
      bwrap = types.attrsOf (types.coercedTo
        (types.listOf (types.either types.str types.attrs))
        (args: {inherit args;})
        (types.submodule bwrapEntryModule));

      # A plain string or path is shorthand for `{ source = <path>; }`.
      mounts = types.attrsOf (types.coercedTo
        (types.either types.str types.path)
        (source: {inherit source;})
        (types.submodule mountModule));
    });
  in {
    _file = ./options.nix;

    options = {
      profiles = mkOption {
        type = types.attrsOf types.deferredModule;
        default = {};
        description = ''
          Attribute set of configurations meant to be imported into one or more
          entries in the {option}`environments` attribute set.

          Use this for attaching names to groups of related options you'd like to
          mix-and-match in {option}`environments`.
        '';
        example = lib.literalExpression ''
          {
            config,
            lib,
            pkgs,
            ...
          }: {
            profiles = {
              basic-tooling = {
                packages = with pkgs; [
                  jq
                  procps
                  stdenv
                ];
              };

              my-little-language = {

              };
            };
          }

          environments = {
            my-stuff = _: {
              imports = with config.profiles; [
                basic-tooling
                my-little-language
              ];
            };
          };
        '';
      };

      environments = mkOption {
        description = ''
          Attribute set of sandbox environments. Each environment combines one
          or more profiles and produces a runnable sandbox script.
        '';
        default = {};
        # A plain attrset definition is config only (the `types.submodule`
        # shorthand); definitions that use `imports` or declare options must be
        # functions, e.g. `environments.foo = {config, ...}: { imports = ...; }`.
        type = types.attrsOf (types.submodule ({
            name,
            config,
            extendModules,
            ...
          } @ environment: {
            # Environment modules (and profiles, which are imported into them)
            # get the same `pkgs` as the enclosing configuration, so they can
            # be written as `{pkgs, ...}: { ... }`.
            config._module.args.pkgs = lib.mkDefault pkgs;

            options = {
              name = mkOption {
                type = types.str;
                default = name;
                description = ''
                  Environment identifier. Defaults to the attribute name in
                  {option}`environments`.
                '';
              };

              enable = mkOption {
                type = types.bool;
                default = true;
                example = false;
                description = ''
                  Whether to enable this sandbox environment. The flake module
                  exports only enabled environments as packages.
                '';
              };

              extend = mkOption {
                type = types.raw;
                readOnly = true;
                default = modules:
                  (extendModules {
                    modules = lib.toList modules;
                  }).config;
                example = lib.literalExpression ''
                  (config.environments.my-environment.extend [
                    ({pkgs, ...}: {
                      packages = with pkgs; [hello];
                    })
                  ]).script
                '';
                description = ''
                  Function that applies additional modules to this environment
                  and returns the resulting configuration (with its own
                  `script`, and its own `extend`). The original environment is
                  unchanged.

                  The result is an evaluated configuration, not a module, so it
                  cannot be used as the definition of another entry in
                  {option}`environments`. To define a new named environment,
                  import the same profiles instead.
                '';
              };

              packages = mkOption {
                type = types.listOf types.package;
                default = [];
                description = ''
                  Packages to be made available inside the sandbox.
                '';
              };

              bubblewrap = lib.mkPackageOption pkgs "bubblewrap" {};

              env = mkOption {
                type = extraTypes.env;
                default = {};
                example = {
                  BAZ = {
                    quote = true;
                    value = "wear sunscreen";
                  };
                  FOO = ''"$BAR"'';
                };
                description = ''
                  Environment variables to set inside the sandbox. Values are
                  shell syntax, expanded on the host when the sandbox starts,
                  unless `quote = true`.
                '';
              };

              envPassthrough = mkOption {
                type = types.listOf (types.strMatching "^[a-zA-Z_][0-9a-zA-Z_]*$");
                default = [];
                example = ["TERM" "COLORTERM" "TZ"];
                description = ''
                  Names of host environment variables to pass into the sandbox
                  unchanged, if they are set. The sandbox otherwise starts with
                  an empty environment. Values in
                  {option}`environments.<name>.env` take precedence.

                  The `basic-tooling` profile passes `TERM` and `COLORTERM`
                  and sets `LANG=C.UTF-8`, a locale that needs no locale data.
                  Passing other locales (`LANG`, `LC_*`) only helps if the
                  sandbox can find their data, e.g. via `LOCALE_ARCHIVE`.
                '';
              };

              args = mkOption {
                type = extraTypes.args;
                default = [];
                example = ["--hostname" "sandbox"];
                description = ''
                  Additional arguments to pass to the bubblewrap
                  {command}`bwrap` executable, as shell words (see `quote`).

                  For mounts, use
                  {option}`environments.<name>.filesystem.mounts` instead: it
                  checks paths and lets each mount be switched off. To switch
                  options off one at a time, or to control where they go on
                  the command line, use {option}`environments.<name>.bwrap`.
                '';
              };

              bwrap = mkOption {
                type = extraTypes.bwrap;
                default = {};
                example = lib.literalExpression ''
                  {
                    # `option` defaults to the label; a list is shorthand for `args`.
                    hostname = [ "sandbox" ];
                    unshare-net = [ ];

                    # Hide the host's ~/.cache, then put one directory back.
                    cache = {
                      option = "tmpfs";
                      args = [ '''"$HOME/.cache"''' ];
                      prefix.perms = [ [ "0700" ] ];
                    };
                    go-cache = {
                      option = "bind";
                      args = [ '''"$HOME/.cache/go-build"''' '''"$HOME/.cache/go-build"''' ];
                      after = [ "cache" ];
                    };

                    # Mask a file in the project: must follow the project bind.
                    dotenv = {
                      option = "ro-bind";
                      args = [ "/dev/null" '''"$project_dir/.env"''' ];
                      after = [ "@project" ];
                      before = [ "@vcs-deny" ];
                    };

                    usr = {
                      option = "tmp-overlay";
                      args = [ "/usr" ];
                      prefix.overlay-src = [ [ "/usr" ] [ "/opt/usr-extra" ] ];
                    };
                  }
                '';
                description = ''
                  {command}`bwrap` options, by label. Each entry is one option
                  (`option`, without the leading `--`) with any number of
                  arguments (`args`), and can be switched off on its own with
                  `enable`. No option's argument count is built in; when
                  entries give the same option different numbers of
                  arguments, evaluation warns. `help` and `version` are
                  refused.

                  A list is shorthand for `{ args = <list>; }`, and `option`
                  defaults to the label, so `hostname = [ "sandbox" ];` passes
                  `--hostname sandbox`.

                  Arguments are shell syntax, like
                  {option}`environments.<name>.args`; besides the host
                  environment, `$project_dir` holds the project directory's
                  absolute path.

                  Modifiers that apply to the next option (`--perms`,
                  `--size`, `--overlay-src`) go in the entry's `prefix`,
                  which is emitted immediately before it.

                  **Order.** bwrap applies options in order: a mount hides
                  earlier mounts at or below its target, and a `--setenv`
                  before `--clearenv` is lost. Entries are ordered
                  by their `after` and `before` lists, which name other
                  entries or one of the launcher's stages (in this order):

                  - `@base`: namespaces, `/proc`, `/dev`, `/tmp`, and the
                    read-only system files and `/nix/store`
                  - `@clearenv`: `--clearenv`
                  - `@seccomp`: the terminal-injection filter
                  - `@args`: {option}`environments.<name>.envPassthrough`,
                    {option}`environments.<name>.args`,
                    {option}`environments.<name>.env`, and the proxy sockets
                  - `@mounts`: {option}`environments.<name>.filesystem.mounts`
                  - `@state-dirs`: {option}`environments.<name>.filesystem.stateDirs`
                  - `@project`: the writable project bind
                  - `@vcs-deny`: the read-only version-control metadata
                    binds ({option}`environments.<name>.filesystem.denyVcsMetadata`)
                  - `@chdir`: `--chdir` to the project, and `HOME`, `USER`,
                    and `PATH`
                  - `@runtime`: {command}`bwrap` arguments given on the
                    command line

                  `after` defaults to `[ "@args" ]` and `before` to
                  `[ "@mounts" ]`, the position of
                  {option}`environments.<name>.args`. To place an entry
                  elsewhere, set both: for example, a mount inside the project
                  directory needs `after = [ "@project" ]` (or it is hidden
                  under the project bind) and
                  `before = [ "@vcs-deny" ]`. Constraints that form a cycle,
                  or that name an unknown entry or stage, are errors. Entries
                  that are not ordered relative to each other are emitted in
                  a fixed order, by label as far as the constraints allow.
                '';
              };

              hooks = mkOption {
                description = ''
                  Lifecycle hooks to run before, during, and after entering the
                  bubblewrap sandbox.
                '';
                default = {};
                type = types.submodule {
                  options = {
                    pre = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Commands to run before entering the bubblewrap sandbox.
                      '';
                    };

                    enter = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Commands to run upon entering the bubblewrap sandbox.
                      '';
                    };

                    exit = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Commands to run upon exiting the bubblewrap sandbox.
                      '';
                    };

                    post = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Commands to run after exiting the bubblewrap sandbox.

                        :::{.warning}
                        These commands run on the host, unsandboxed, against a
                        project directory the sandboxed CLI may have modified.
                        Running tools that read project configuration here
                        (for example {command}`git status`, which honors
                        `core.fsmonitor` from repository config) can execute
                        code the CLI planted.
                        :::
                      '';
                    };
                  };
                };
              };

              script = mkOption {
                type = types.package;
                readOnly = true;
                defaultText = "<derivation>";
                default = let
                  withoutProxy =
                    self'.legacyPackages.makeSandbox.override {
                      inherit (config) bubblewrap;
                    } {
                      inherit (config) name args env envPassthrough packages;

                      applySeccomp = config.seccomp.enable;
                      inherit (config.seccomp) denyTerminalInjection;

                      preHook = config.hooks.pre;
                      enterHook = config.hooks.enter;
                      exitHook = config.hooks.exit;
                      postHook = config.hooks.post;

                      llmPackage = config.llm.package;
                      llmCmd = config.llm.cmd;
                      llmArgs = config.llm.args;

                      vcsMetadataDirs =
                        lib.optionals config.filesystem.denyVcsMetadata
                        config.filesystem.vcsMetadataDirs;

                      # Values are rendered as shell words (escaped only when
                      # `quote = true`); the launcher expands them.
                      stateDirs = lib.pipe config.filesystem.stateDirs [
                        lib.attrValues
                        (lib.filter (dir: dir.enable))
                        (map (dir: {
                          inherit (dir) name;
                          target = toString dir.target;
                        }))
                      ];

                      # Enabled mounts in order of `target` as written, so that
                      # a mount inside another's target comes after it.
                      mounts = lib.pipe config.filesystem.mounts [
                        (lib.filterAttrs (_: mount: mount.enable))
                        (lib.mapAttrsToList (label: mount: let
                          where = "environments.${config.name}.filesystem.mounts.${label}";
                          arity = extraTypes.mountArity.${mount.type};
                        in
                          if arity == 2 && mount.source == null
                          then throw "${where}: `${mount.type}` needs a `source`"
                          else if arity == 1 && mount.source != null
                          then throw "${where}: `${mount.type}` takes no `source`"
                          else {
                            inherit label arity;
                            inherit (mount) type;
                            source = lib.optionalString (mount.source != null) (toString mount.source);
                            target = toString mount.target;
                          }))
                        (lib.sort (a: b: a.target < b.target))
                      ];

                      # `bwrap` entries, grouped by the launcher stage they
                      # follow.
                      bwrapEntries = let
                        where = "environments.${config.name}.bwrap";
                        ordered = bwrapLib.order {
                          inherit where;
                          entries = config.bwrap;
                        };
                      in
                        lib.foldr lib.warn ordered.gaps
                        (bwrapLib.mismatchWarnings where ordered.mismatches);
                    };

                  withProxy = pkgs.writers.writeBashBin (lib.getName withoutProxy) {} ''
                    exec ${lib.getExe config.proxy.script} ${lib.getExe withoutProxy} "$@"
                  '';

                  drv =
                    if config.proxy.enable
                    then withProxy
                    else withoutProxy;
                in
                  drv.overrideAttrs (_: prevAttrs: {
                    passthru =
                      (prevAttrs.passthru or {})
                      // {
                        inherit environment;
                      };
                  });

                description = ''
                  The generated script that enters the environment.
                '';
              };

              llm = mkOption {
                description = ''
                  LLM CLI configuration (package, command, arguments, and
                  prompt) used inside this environment.
                '';
                default = {};
                type = types.submodule (llm: {
                  # Lets LLM profiles keep CLI-specific settings here (e.g. the
                  # `claude-code` profile's `disallowedTools`).
                  freeformType = types.anything;

                  options = {
                    package = mkOption {
                      type = types.package;
                      default = pkgs.coreutils;
                      defaultText = "<derivation>";
                      description = ''
                        The LLM CLI package.
                      '';
                    };

                    cmd = mkOption {
                      type = types.nonEmptyStr;
                      default = llm.config.package.meta.mainProgram or (lib.getName llm.config.package);
                      defaultText = "llm.config.package.meta.mainProgram or lib.getName llm.config.package";
                      description = ''
                        Name of the CLI executable.
                      '';
                    };

                    args = mkOption {
                      type = extraTypes.args;
                      default = [];
                      description = ''
                        Additional command-line arguments to pass to the CLI.
                      '';
                    };

                    prompt = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Custom system prompt text for the LLM CLI within this
                        sandbox.

                        :::{.note}
                        This option is merely a convenience; in order to use
                        the prompt stored herein, you will have to pass it as
                        the value of an environment variable, CLI argument, or
                        configuration file parameter for the LLM CLI in
                        question.  For instance, with {command}`claude-code`,
                        you could use this prompt as the value of the
                        `--append-system-prompt` CLI argument.
                        :::
                      '';
                    };
                  };

                  config = {
                    prompt = builtins.readFile ./sandbox-prompt.txt;
                  };
                });
              };

              proxy = mkOption {
                description = ''
                  HTTP proxy configuration for filtering of network traffic to
                  and from the sandbox.

                  :::{.note}
                  Uses the [glider](https://github.com/nadoo/glider) forward
                  proxy.
                  :::
                '';
                default = {};
                type = types.submodule (proxy: {
                  options = {
                    enable = lib.mkEnableOption "HTTP proxy with domain allowlist filtering" // {default = true;};

                    package = lib.mkPackageOption pkgs "glider" {};

                    allowList = mkOption {
                      type = types.listOf types.str;
                      default = [];
                      description = ''
                        Domain names allowed through the proxy. Each entry also
                        allows its subdomains, on any port. Requests for other
                        destinations, including IP addresses, are rejected
                        without being resolved.
                      '';
                    };

                    extraConfig = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Additional Glider configuration lines to append.
                      '';
                    };

                    extraRules = mkOption {
                      type = types.lines;
                      default = "";
                      description = ''
                        Addition Glider rule specifications.
                      '';
                    };

                    script = mkOption {
                      type = types.package;
                      readOnly = true;
                      defaultText = "<derivation>";
                      default =
                        self'.legacyPackages.makeSandboxProxy.override {
                          glider = proxy.config.package;
                        } {
                          inherit (config) name;
                          inherit (proxy.config) allowList extraConfig extraRules;
                        };
                    };
                  };
                });
              };

              seccomp = mkOption {
                description = ''
                  Options related to system call filtering in the sandbox
                  using the {command}`apply-seccomp` program.

                  :::{.note}
                  System calls are filtered using [the `apply-seccomp` program](https://github.com/anthropic-experimental/sandbox-runtime/tree/7a725a314f8ce0a6404f275292d8eec557ba949a/vendor/seccomp-src)
                  from the [`anthropic-experimental/sandbox-runtime`](https://github.com/anthropic-experimental/sandbox-runtime)
                  project.

                  See [the "Unix Socket Restrictions (Linux)" section](https://github.com/anthropic-experimental/sandbox-runtime#unix-socket-restrictions-linux)
                  from that project's documentation for details on the goals of
                  this program and how it achieves them.
                  :::
                '';
                default = {};
                type = types.submodule {
                  options = {
                    enable = mkOption {
                      type = types.bool;
                      default = true;
                      description = ''
                        When enabled, run the LLM CLI under the
                        {command}`apply-seccomp` wrapper command that causes
                        certain system calls to be blocked.

                        :::{.warning}
                        Among other things, this blocks creating `AF_UNIX`
                        sockets. With it disabled, the CLI can connect to any
                        Unix socket reachable through a bind mount (read-only
                        binds don't prevent `connect(2)`), such as the Nix
                        daemon socket under `/nix/var/nix`, and so reach
                        services outside the proxy.
                        :::
                      '';
                    };

                    denyTerminalInjection = mkOption {
                      type = types.bool;
                      default = true;
                      description = ''
                        Apply a seccomp filter to the whole sandbox that refuses
                        the `TIOCSTI` and `TIOCLINUX` ioctls.

                        The sandbox shares the host's terminal. Without this
                        filter, a process inside can push keystrokes into the
                        terminal's input queue, and whatever is still queued
                        when the sandbox exits is run by the host shell
                        (CVE-2017-5226). Linux 6.2 and later can refuse
                        `TIOCSTI` system-wide (`dev.tty.legacy_tiocsti = 0`),
                        but not every distribution enables that.

                        This is independent of
                        {option}`environments.<name>.seccomp.enable`.
                      '';
                    };
                  };
                };
              };

              filesystem = mkOption {
                description = ''
                  Host filesystem protections applied to the writable project
                  directory before {command}`bwrap` is invoked.
                '';
                default = {};
                type = types.submodule {
                  options = {
                    denyVcsMetadata = mkOption {
                      type = types.bool;
                      default = true;
                      description = ''
                        Bind every recognized version-control metadata root
                        (see {option}`environments.<name>.filesystem.vcsMetadataDirs`)
                        found under the project directory read-only inside the
                        sandbox. When a root is a gitlink file (a submodule or
                        linked worktree), both the file and the directory it
                        points to are locked, as long as both are inside the
                        project.

                        This stops the sandboxed CLI from modifying existing
                        repositories to plant code that runs on the host
                        *after* the sandbox exits — for example
                        `.git/hooks/*`, or `core.fsmonitor`, `core.hooksPath`,
                        or aliases in `.git/config`, or the `.jj` equivalents.

                        If a metadata root, or the path a gitlink points to,
                        is reached through a symlink inside the project, the
                        sandbox refuses to start: the CLI could replace that
                        symlink, which a bind mount cannot cover.

                        :::{.warning}
                        Only metadata roots that exist at launch are protected.
                        Read-only binds cannot stop the CLI from creating a new
                        repository (say, `some/dir/.git`) elsewhere in the
                        project, and host-side tools such as
                        {command}`git status` will honor its configuration.
                        Hooks that live in the working tree (e.g.
                        `core.hooksPath = .husky`, hooks symlinked to tracked
                        files, or `pre-commit` configuration) are not
                        protected either.
                        :::

                        :::{.note}
                        Locking is whole-root: with this enabled the CLI cannot
                        write to `.git`/`.jj` at all, so committing from inside
                        the sandbox fails, and so do most {command}`jj`
                        commands, which snapshot the working copy. Disable this
                        option (or narrow
                        {option}`environments.<name>.filesystem.vcsMetadataDirs`)
                        if the CLI must write version-control state.
                        :::
                      '';
                    };

                    vcsMetadataDirs = mkOption {
                      type = types.listOf (types.strMatching "[^/:]+");
                      default = [".git" ".jj"];
                      description = ''
                        Names recognized as version-control metadata roots.
                        Every match found under the project directory is bound
                        read-only when
                        {option}`environments.<name>.filesystem.denyVcsMetadata`
                        is enabled. Entries are {command}`find -name` patterns,
                        so shell globs work; they may not contain `/` or `:`.

                        Recognition is by name and resolved at runtime, so
                        nested repositories, submodules, and linked worktrees
                        are all covered by the same rule.
                      '';
                    };

                    mounts = mkOption {
                      type = extraTypes.mounts;
                      default = {};
                      example = lib.literalExpression ''
                        {
                          # Shorthand: read-only, optional, same path inside.
                          notes = "~/notes";

                          # Switch off a mount that a profile sets up.
                          go-build-cache.enable = false;

                          data = {
                            type = "bind";
                            source = "/srv/data";
                            target = "/data";
                          };

                          scratch = {
                            type = "tmpfs";
                            target = "/scratch";
                          };
                        }
                      '';
                      description = ''
                        Host paths and other {command}`bwrap` filesystem
                        operations to set up in the sandbox, by label. Every
                        entry can be switched on or off on its own with
                        `enable`, so mounts that profiles set up can be
                        disabled, or enabled, one at a time.

                        A plain string or path is shorthand for
                        `{ source = <path>; }`: an optional, read-only bind of
                        that host path at the same place inside the sandbox
                        (`--ro-bind-try`).

                        `source` and `target` are shell syntax, like
                        {option}`environments.<name>.args`: the shell expands
                        them on the host when the sandbox starts (`~`, `$VAR`,
                        globs, and so on). Quote what must not be split, e.g.
                        `'''"$HOME/My Files"'''`, or set
                        `{ value = ...; quote = true; }` to pass a path
                        literally. Each must expand to exactly one absolute
                        path; the launcher stops with an error otherwise.

                        Mounts are applied after
                        {option}`environments.<name>.args`, in order of
                        `target` as written, so a mount inside another's target
                        comes after it. For other orders, use
                        {option}`environments.<name>.bwrap`.

                        The built-in profiles mount their ecosystems' caches
                        and configuration, including credential files their
                        tools need (such as `~/.npmrc` or `~/.aws`). Read-only
                        stops the sandbox from changing a mounted file, not
                        from reading it.
                      '';
                    };

                    stateDirs = mkOption {
                      default = {};
                      example = lib.literalExpression ''
                        {
                          claude-code.target = "~/.claude";
                        }
                      '';
                      description = ''
                        Persistent directories owned by the sandbox, typically
                        an LLM CLI's configuration and login state.

                        Each entry is stored on the host at
                        `''${XDG_STATE_HOME:-~/.local/state}/bubbllmwrap/<name>`
                        (created with mode `0700` if missing) and bound
                        read-write at its `target` inside the sandbox.

                        Use this instead of binding the host's own configuration
                        directory. Many CLIs run commands named in their config
                        (hooks, MCP servers, notifiers), so a writable bind of
                        the host's config lets the sandboxed CLI plant commands
                        that the host CLI later runs unsandboxed.
                      '';
                      type = types.attrsOf (types.submodule ({name, ...}: {
                        options = {
                          enable =
                            lib.mkEnableOption "this state directory"
                            // {default = true;};

                          name = mkOption {
                            type = types.strMatching "[A-Za-z0-9_][A-Za-z0-9._-]*";
                            default = name;
                            defaultText = lib.literalMD "the attribute name";
                            description = ''
                              Name of the directory under the host-side state
                              root. Environments that use the same name share
                              the directory.
                            '';
                          };

                          target = mkOption {
                            type = extraTypes.shellValue;
                            example = "~/.claude";
                            description = ''
                              Where to mount the directory inside the sandbox.
                              Shell syntax, expanded on the host when the
                              sandbox starts (unless `quote = true`); it must
                              expand to one absolute path.
                            '';
                          };
                        };
                      }));
                    };
                  };
                };
              };
            };
          }));
      };
    };
  })
