{pkgs, ...}: {
  _file = ./js.nix;

  profiles = {
    js = {
      filesystem.mounts = {
        npm-cache = "~/.npm";
        yarn = "~/.yarn";
        yarn-cache = "~/.cache/yarn";
        pnpm-store = "~/.local/share/pnpm";
        bun = "~/.bun";
        npmrc = "~/.npmrc";
        yarnrc = "~/.yarnrc";
        yarnrc-yml = "~/.yarnrc.yml";
        pnpm-config = "~/.config/pnpm";
        yarn-config = "~/.config/yarn";
        npm-config = "~/.config/npm";
      };

      packages = with pkgs; [
        nodejs
        yarn
        pnpm
        bun
        typescript
        typescript-language-server
        eslint
        prettier
      ];
    };
  };
}
