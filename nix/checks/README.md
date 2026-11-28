# Sandbox Tests

This directory contains a NixOS VM test for the bubblewrap sandbox, and
evaluation-only tests for the ordering of `bwrap` entries.

## Test files

- `bwrap-entries.nix`: unit tests (`lib.runTests`) for
  `nix/lib/bwrap-entries.nix`: default placement and label order, `after`
  and `before` between entries and against the launcher's stages, `prefix`
  rendering, disabled entries, argument-count mismatches, and the errors for
  cycles, unknown references, reserved labels, and invalid option names. No
  VM needed; wired up as `checks.<system>.bwrap-entries`.

- `eval-sandbox.nix`: a NixOS VM test that exercises **every canned environment**
  (the `<llm>-<language>` cross-product). For each environment it swaps in a fake
  LLM CLI that runs assertions covering:
  - Environment variables (simple, quoted-with-spaces, numeric)
  - Package availability (each profile package's `mainProgram` is on `PATH`)
  - Project directory access (reads `./test.txt` from the bind-mounted project)
  - Filesystem isolation (`cd /nope` is refused)
  - Proxy configuration (`http(s)_proxy` / `HTTP(S)_PROXY` are set)
  - Network filtering (an allowed host returns `200`; a blocked host returns `403`/`502`)
  - Lifecycle hooks (`pre`, `enter`, `exit`, `post` phases run)
  - `bwrap` entries: list shorthand (`hostname`), a `--perms` prefix, an
    entry ordered by `after` against label order, a mask placed after the
    project bind (`@project`), and an overlay with an `--overlay-src` prefix

The check is wired up in [`nix/checks.nix`](../checks.nix) as
`checks.<system>.eval-sandbox`.

## Running tests

```bash
# Run the sandbox test
nix build .#checks.x86_64-linux.eval-sandbox -L

# Run the bwrap entry ordering tests (no KVM needed)
nix build .#checks.x86_64-linux.bwrap-entries -L

# Or use nix flake check to run all checks
nix flake check
```

## Test structure

The test:

- Derives a test environment from each canned environment via `.extend`,
  forcing in a fake LLM package that serves as the assertion runner.
- Boots a single NixOS VM running nginx, which serves both an allowed and a
  blocked virtual host (resolved via `/etc/hosts`) to validate proxy filtering.
- Runs each environment's generated `script` against a temporary project
  directory and asserts it exits successfully.

The test runs inside a NixOS VM with the permissions bubblewrap needs, making it
possible to test actual isolation.
