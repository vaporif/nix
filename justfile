alias s:= switch
alias l:= llm-update
alias g:= gc
# List available recipes
default:
    @just --list

# Run all fast linters (no flake check)
check: lint-lua lint-nix lint-json lint-toml lint-shell lint-actions check-typos check-pinned

# Run fast linters + full flake check (slow: evaluates configs, builds VM tests)
check-all: check flake-check

# Lint nvim lua with selene
lint-lua:
    cd config/nvim && selene lua after init.lua
    stylua --check config/

# Format lua files
fmt-lua:
    stylua config/

# Lint nix files (fast: formatting + static analysis only)
lint-nix:
    alejandra --check . --exclude ./result --exclude ./.direnv --exclude ./.claude/worktrees
    statix check -i .direnv -i .claude/worktrees
    deadnix --fail --exclude result .claude/worktrees -- .

# Full flake check (slow: evaluates every config, builds VM tests)
flake-check:
    nix flake check

# Format nix files
fmt-nix:
    alejandra . --exclude ./result --exclude ./.direnv --exclude ./.claude/worktrees

# Validate JSON configs
lint-json:
    jq empty config/karabiner/karabiner.json

# Lint TOML files
lint-toml:
    taplo check

# Format TOML files
fmt-toml:
    taplo fmt

# Lint shell scripts
lint-shell:
    shellcheck -S style -o all scripts/*.sh

# Lint GitHub Actions
lint-actions:
    actionlint

# Check for typos
check-typos:
    typos

# Verify inputs are pinned
check-pinned:
    @echo "Checking all inputs are pinned..."
    @if [ ! -f flake.lock ]; then echo "ERROR: flake.lock missing" >&2; exit 1; fi
    @if grep -q '"type": "indirect"' flake.lock; then \
        echo "ERROR: indirect inputs found" >&2; \
        grep -n '"type": "indirect"' flake.lock >&2; \
        exit 1; \
    fi
    @if grep -nE '^\s*-?\s*uses:' .github/workflows/*.yml | grep -vE 'uses:\s*[^@[:space:]]+@[0-9a-f]{40}(\s|$)' >&2; then \
        echo "ERROR: workflow actions must be pinned to a full commit SHA" >&2; \
        exit 1; \
    fi
    @echo "All inputs properly pinned."

# Format all
fmt: fmt-lua fmt-nix fmt-toml

# Apply configuration with pretty output. On NixOS pass the host
# (personal-nixos | work-nixos); defaults to the current hostname.
switch host="":
    #!/usr/bin/env bash
    set -euo pipefail
    bash claude/update.sh --check || true
    bash scripts/update-codex.sh --check || true
    bash scripts/check-superpowers.sh || true
    if [[ "$(uname)" == "Darwin" ]]; then
        bash scripts/update-librewolf.sh --check || true
        nom build ".#darwinConfigurations.burnedapple.system"
        [[ -e /run/current-system ]] && nvd diff /run/current-system ./result || true
        sudo -H nix-env --profile /nix/var/nix/profiles/system --set ./result
        sudo ./result/activate
    else
        host="{{host}}"
        [[ -n "$host" ]] || host="$(hostname -s)"
        nom build ".#nixosConfigurations.${host}.config.system.build.toplevel"
        [[ -e /run/current-system ]] && nvd diff /run/current-system ./result || true
        sudo -H nix-env --profile /nix/var/nix/profiles/system --set ./result
        sudo ./result/bin/switch-to-configuration switch
        # Reload tmux config in the running server, if any
        if command -v tmux >/dev/null && tmux info &>/dev/null; then
            tmux source-file "${XDG_CONFIG_HOME:-$HOME/.config}/tmux/tmux.conf" || true
        fi
    fi

# Mark the locked superpowers brainstorming skill as reviewed against our splice-ins
accept-superpowers:
    bash scripts/check-superpowers.sh --accept

# Bump claude/package.nix to the latest Anthropic release
update-claude:
    bash claude/update.sh

# Bump pkgs/codex.nix to the latest openai/codex release
update-codex:
    bash scripts/update-codex.sh

# Bump pkgs/librewolf-unwrapped/src.json to the latest LibreWolf release
update-librewolf:
    bash scripts/update-librewolf.sh

# Bump all vendored LLM tools (claude-code + codex)
llm-update: update-claude update-codex

# Set up git hooks
setup-hooks:
    lefthook install

# Regenerate docs/keymaps.md from source files
keymaps:
    nvim -l scripts/dump-keymaps.lua config/nvim/lua > docs/keymaps.md

# Build and push to cachix. On NixOS pass the host (personal-nixos | work-nixos);
# defaults to the current hostname.
cache host="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ "$(uname)" == "Darwin" ]]; then
        cachix_name=$(nix eval --raw ".#darwinConfigurations.burnedapple.config.custom.cachix.name")
        nix build ".#darwinConfigurations.burnedapple.system"
    else
        host="{{host}}"
        [[ -n "$host" ]] || host="$(hostname -s)"
        cachix_name=$(nix eval --raw ".#nixosConfigurations.${host}.config.custom.cachix.name")
        nix build ".#nixosConfigurations.${host}.config.system.build.toplevel"
    fi
    [[ -n "$cachix_name" ]] && cachix push "$cachix_name" ./result

# Delete generations older than X days and garbage collect (e.g., just gc 30d)
gc age:
    sudo nix-collect-garbage --delete-older-than {{ age }}
    nix-collect-garbage --delete-older-than {{ age }}
