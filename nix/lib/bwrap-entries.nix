# Orders `environments.<name>.bwrap` entries relative to each other and to the
# launcher's own stages, and renders them as shell words.
#
# Entries form a DAG (as in Home Manager's `lib.hm.dag`): each names the
# entries or stages it must come `after` and `before`, and the result is a
# topological sort (`lib.toposort`). bwrap's modifier options (`--perms`,
# `--size`, `--overlay-src`) must come *immediately* before the option they
# modify, which a partial order can't express; an entry carries them in its
# `prefix` and is emitted as one unit.
{lib}: let
  inherit (lib) concatMap concatStringsSep elem filter;

  # The launcher's stages, in the order `nix/pkgs/sandbox/sandbox.sh` passes
  # them to bwrap (keep the two in sync). Entries refer to them as `@<stage>`.
  stages = [
    "base"
    "clearenv"
    "seccomp"
    "args"
    "mounts"
    "state-dirs"
    "project"
    "vcs-deny"
    "chdir"
    "runtime"
  ];

  # Entries land between two adjacent stages; `start` is the gap before the
  # first. Each other gap is named after the stage it follows.
  gaps = ["start"] ++ stages;

  anchor = stage: "@${stage}";
  anchors = map anchor stages;

  # bwrap option names, without the leading `--`. Only the syntax is checked;
  # whether bwrap knows the option is up to bwrap.
  optionPattern = "[a-zA-Z0-9][a-zA-Z0-9-]*";
  isAllowedOption = option:
    builtins.match optionPattern option != null && !elem option ["help" "version"];

  invocation = option: args:
    concatStringsSep " " ([(lib.escapeShellArg "--${option}")] ++ map toString args);

  # `prefix` as a flat list of `{ option; args; }`, in attribute-name order and
  # then list order.
  prefixInvocations = entry:
    concatMap
    (option: map (args: {inherit option args;}) entry.prefix.${option})
    (lib.attrNames entry.prefix);

  order = {
    # Where the entries are defined, for messages, e.g.
    # `environments.foo.bwrap`.
    where,
    # Attribute set of `{ enable; option; args; prefix; after; before; }` by
    # label. `args` (and the lists in `prefix`) may hold anything `toString`
    # renders as shell words.
    entries,
  }:
  # Returns `{ gaps; mismatches; }`: `gaps.<gap>` lists `{ label; words; }`
  # for the entries that land in that gap, in order; `mismatches.<option>`
  # maps labels to the argument counts they give an option that isn't given
  # the same count everywhere.
  let
    labels = lib.attrNames entries;
    enabled = lib.filterAttrs (_: entry: entry.enable) entries;

    checked = lib.mapAttrs (label: entry: let
      at = "${where}.${label}";
      badPrefix = filter (option: !isAllowedOption option) (lib.attrNames entry.prefix);
      unknown = field:
        filter (ref: !(elem ref anchors || elem ref labels)) entry.${field};
      failUnknown = field:
        throw ''
          ${at}.${field}: no entry or stage named ${concatStringsSep ", " (map (r: "`${r}`") (unknown field))}.
          Stages are ${concatStringsSep ", " anchors}.'';
    in
      if lib.hasPrefix "@" label
      then throw "${at}: labels starting with `@` are reserved for the launcher's stages"
      else if badPrefix != []
      then throw "${at}.prefix: not a bwrap option name: ${concatStringsSep ", " (map (o: "`${o}`") badPrefix)}"
      else if unknown "after" != []
      then failUnknown "after"
      else if unknown "before" != []
      then failUnknown "before"
      else entry)
    enabled;

    # References to disabled entries are allowed, and don't constrain.
    known = ref: elem ref anchors || enabled ? ${ref};

    nodes =
      lib.imap0 (i: stage: {
        name = anchor stage;
        after = lib.optional (i > 0) (anchor (builtins.elemAt stages (i - 1)));
        before = [];
      })
      stages
      ++ lib.mapAttrsToList (label: entry: {
        name = label;
        after = filter known entry.after;
        before = filter known entry.before;
        inherit entry;
      })
      checked;

    # As in Home Manager's `topoSort`: fold each `before` into the other
    # node's `after`, then sort. Unrelated nodes keep their input order: the
    # stages, then the entries by label.
    normalized = map (node:
      node
      // {
        after = node.after ++ map (other: other.name) (filter (other: elem node.name other.before) nodes);
      })
    nodes;

    sorted = lib.toposort (a: b: elem a.name b.after) normalized;

    render = entry:
      concatStringsSep " " (
        map (i: invocation i.option i.args) (prefixInvocations entry)
        ++ [(invocation entry.option entry.args)]
      );

    grouped =
      (lib.foldl' (acc: node:
          if node ? entry
          then
            acc
            // {
              gaps =
                acc.gaps
                // {
                  ${acc.gap} =
                    acc.gaps.${acc.gap}
                    ++ [
                      {
                        label = node.name;
                        words = render node.entry;
                      }
                    ];
                };
            }
          else acc // {gap = lib.removePrefix "@" node.name;}) {
          gap = "start";
          gaps = lib.genAttrs gaps (_: []);
        }
        sorted.result).gaps;

    # Argument counts per option across all enabled entries (prefixes
    # included); options given different counts are reported.
    counts = lib.pipe checked [
      (lib.mapAttrsToList (label: entry:
        map (i: {
          inherit label;
          inherit (i) option;
          count = builtins.length i.args;
        }) (prefixInvocations entry ++ [{inherit (entry) option args;}])))
      lib.concatLists
      (lib.groupBy (i: i.option))
    ];

    mismatches = lib.pipe counts [
      (lib.filterAttrs (_: is: builtins.length (lib.unique (map (i: i.count) is)) > 1))
      (lib.mapAttrs (_: is: lib.mapAttrs (_: map (i: i.count)) (lib.groupBy (i: i.label) is)))
    ];
  in
    if sorted ? result
    then {
      gaps = grouped;
      inherit mismatches;
    }
    else
      throw ''
        ${where}: the `after`/`before` constraints form a cycle through ${concatStringsSep ", " (map (node: "`${node.name}`") sorted.cycle)}.
        Entries default to `after = [ "@args" ]` and `before = [ "@mounts" ]`; to place an entry
        relative to another stage, set both.'';

  # One message per option in `mismatches`.
  mismatchWarnings = where: mismatches:
    lib.mapAttrsToList (option: byLabel: ''
      ${where}: `--${option}` is given different numbers of arguments: ${
        concatStringsSep ", " (lib.mapAttrsToList (label: counts: "`${label}` (${concatStringsSep ", " (map toString counts)})") byLabel)
      }.'')
    mismatches;
in {
  inherit stages gaps anchors optionPattern isAllowedOption order mismatchWarnings;

  defaultAfter = [(anchor "args")];
  defaultBefore = [(anchor "mounts")];
}
