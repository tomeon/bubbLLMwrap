{pkgs, ...}: {
  _file = ./rust.nix;

  profiles = {
    rust = {
      filesystem.mounts = {
        cargo-registry = "~/.cargo/registry";
        cargo-git = "~/.cargo/git";
        cargo-config = "~/.cargo/config";
        cargo-config-toml = "~/.cargo/config.toml";
        cargo-credentials = "~/.cargo/credentials";
        cargo-credentials-toml = "~/.cargo/credentials.toml";
      };

      packages = with pkgs; [
        rustc
        cargo
        rustfmt
        clippy
        rust-analyzer
      ];
    };
  };
}
