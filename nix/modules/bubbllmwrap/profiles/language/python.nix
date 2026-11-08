{pkgs, ...}: {
  _file = ./python.nix;

  profiles = {
    python = {
      filesystem.mounts = {
        pip-cache = "~/.cache/pip";
        poetry-cache = "~/.cache/pypoetry";
        uv-cache = "~/.cache/uv";
        poetry-config = "~/.config/pypoetry";
        uv-config = "~/.config/uv";
        pip-config = "~/.pip";
        pypirc = "~/.pypirc";
      };

      packages = with pkgs; [
        python3
        python3Packages.pip
        python3Packages.virtualenv
        poetry
        ruff
        pyright
        uv
      ];
    };
  };
}
