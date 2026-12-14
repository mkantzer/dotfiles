#!/usr/bin/env bash
# Renders secrets/<name>.tpl with the 1Password CLI and installs each on weaver through
# install-home-assistant-secret (modules/nixos/home-assistant.nix). Rendered values stay in memory.
#
# Usage: push-secrets.sh [name ...]   (default: every template; name is the file name without .tpl)
# WEAVER_HOST overrides the SSH destination (default: weaver).
set -euo pipefail

host=${WEAVER_HOST:-weaver}
cd "$(dirname "$0")/secrets"

if [ $# -eq 0 ]; then
  set -- *.tpl
  set -- "${@%.tpl}"
fi

for name in "$@"; do
  if [[ ! $name =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "invalid secret name: $name" >&2
    exit 1
  fi
  rendered=$(op inject --in-file "$name.tpl")
  # shellcheck disable=SC2029 # name is validated above
  printf '%s\n' "$rendered" | ssh "$host" sudo /run/current-system/sw/bin/install-home-assistant-secret "$name"
done
