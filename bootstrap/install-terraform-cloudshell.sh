#!/usr/bin/env bash
# Installs Terraform in AWS CloudShell (persists in $HOME/bin across sessions).
set -euo pipefail

TF_VERSION="${TF_VERSION:-1.13.4}"

mkdir -p "$HOME/bin"
cd /tmp
curl -fsSLO "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_amd64.zip"
unzip -o "terraform_${TF_VERSION}_linux_amd64.zip" terraform -d "$HOME/bin"
rm -f "terraform_${TF_VERSION}_linux_amd64.zip"

grep -q 'HOME/bin' "$HOME/.bashrc" || echo 'export PATH="$HOME/bin:$PATH"' >> "$HOME/.bashrc"
export PATH="$HOME/bin:$PATH"

terraform version
