{pkgs, ...}: {
  _file = ./devops.nix;

  profiles = {
    devops = {
      filesystem.mounts = {
        kube = "~/.kube";
        aws = "~/.aws";
        helm-cache = "~/.cache/helm";
        terraform = "~/.terraform.d";
        docker = "~/.docker";
        containers-config = "~/.config/containers";
        helm-config = "~/.config/helm";
      };

      packages = with pkgs; [
        awscli2
        podman
        kubernetes-helm
        kubectl
        opentofu
        pgcli
        cloudflared
      ];
    };
  };
}
