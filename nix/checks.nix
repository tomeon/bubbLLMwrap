{self, ...}: {
  perSystem = {
    bubbllmwrapScope,
    config,
    ...
  }: {
    checks = {
      bwrap-entries = bubbllmwrapScope.callPackage ./checks/bwrap-entries.nix {};

      eval-sandbox = bubbllmwrapScope.callPackage ./checks/eval-sandbox.nix {
        inherit (config) bubbllmwrap;
      };

      options-docs = bubbllmwrapScope.callPackage ./checks/options-docs.nix {
        inherit self;
      };
    };
  };
}
