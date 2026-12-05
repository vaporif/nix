{
  config,
  pkgs,
  lib,
  sandboxShared,
  ...
}: let
  cfg = config.custom;
  bwrap = lib.getExe pkgs.bubblewrap;
  claude = lib.getExe pkgs.claude-code;
  codex = lib.getExe pkgs.codex;

  # Every agent shares agents.slice, so concurrent builds are capped together
  # and the ssh/tmux session keeps its memory instead of being swapped into
  # zram. `systemd-run --scope` execs in place, so the wrapper PID that the
  # tuicr broker watches survives. Skipped when no user bus is reachable.
  agentScope = ''
    launcher=()
    if [[ -S "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus" ]]; then
      launcher=(${lib.getExe' pkgs.systemd "systemd-run"} --user --scope --quiet --collect --slice=agents.slice --)
    fi
  '';

  # Per sandbox; jobservers do not span sessions, so this mostly caps the
  # memory of concurrent agent builds.
  # Nextest threads are deliberately not set: its env var outranks a repo's
  # nextest.toml and would override profiles that serialize tests.
  buildJobs = ''
    CARGO_BUILD_JOBS=4
    export CARGO_BUILD_JOBS
  '';

  # Prepended to the sandbox PATH. SCHED_IDLE is inherited, so rustc, build
  # scripts and their cc1plus all yield to the agent's own TUI. Putting the
  # whole slice at idle instead starved the TUI along with its builds.
  cargoIdle = pkgs.writeShellScriptBin "cargo" ''
    self="$(readlink -f "$0")"
    while IFS= read -r candidate; do
      [[ "$(readlink -f "$candidate")" == "$self" ]] && continue
      exec ${lib.getExe' pkgs.util-linux "chrt"} --idle 0 "$candidate" "$@"
    done < <(type -ap cargo)
    echo "cargo: not found on PATH" >&2
    exit 127
  '';

  # Claude Code runs every Bash tool call, hook and stdio MCP server as
  # `$CLAUDE_CODE_SHELL_PREFIX '<command line>'`. Niceness is inherited, so
  # ast-grep, test runners and anything else an agent starts lose each CPU to
  # the TUIs instead of starving them. ionice is left out: the VM's disks use
  # the `none` scheduler, which ignores it.
  shellNice = pkgs.writeShellScript "claude-shell-nice" ''
    exec ${lib.getExe' pkgs.coreutils "nice"} -n 10 ${lib.getExe pkgs.bash} -c "$1"
  '';

  claudeLinux = pkgs.writeShellScriptBin "claude-sandboxed" ''
    bind_ro() { [[ -e "$1" ]] && args+=(--ro-bind "$1" "$1"); }
    bind_rw() { [[ -e "$1" ]] && args+=(--bind "$1" "$1"); }
    pass_env() { [[ -n "''${!1:-}" ]] && args+=(--setenv "$1" "''${!1}"); }

    # Pre-load secrets before sandbox
    ${sandboxShared.secretPreload}
    ${sandboxShared.ghTokenPreload}
    ${sandboxShared.tuicrBrokerPreload}
    ${buildJobs}
    ${agentScope}
    CLAUDE_SANDBOX=1
    export CLAUDE_SANDBOX
    CARGO_NET_GIT_FETCH_WITH_CLI=true
    export CARGO_NET_GIT_FETCH_WITH_CLI
    LIBCLANG_PATH="${pkgs.libclang.lib}/lib"
    export LIBCLANG_PATH
    # Own sccache server per sandbox (socket on the private /tmp): a host
    # server would run sandbox-supplied compiler args outside bwrap.
    SCCACHE_SERVER_UDS=/tmp/sccache.sock
    export SCCACHE_SERVER_UDS

    mkdir -p "$HOME/.claude" "$HOME/.cache/nix" "$HOME/.cache/huggingface" "$HOME/.cache/sccache"

    args=(
      --unshare-ipc
      --unshare-pid
      --unshare-uts
      --unshare-cgroup
      --die-with-parent
      --clearenv

      --dev /dev
      --proc /proc
      --tmpfs /tmp

      # Nix store (ro) + daemon socket (rw for connect())
      --ro-bind /nix /nix
      --bind /nix/var/nix/daemon-socket /nix/var/nix/daemon-socket

      # System config (selective — avoid exposing all of /etc)
      --ro-bind /etc/resolv.conf /etc/resolv.conf
      --ro-bind /etc/ssl /etc/ssl
      --ro-bind /etc/hosts /etc/hosts
      --ro-bind /etc/passwd /etc/passwd
      --ro-bind /etc/group /etc/group
      --ro-bind /etc/nix /etc/nix
      --ro-bind /etc/static /etc/static
      --ro-bind /etc/profiles /etc/profiles
      --symlink /etc/static/claude-code /etc/claude-code
      --ro-bind /run/current-system /run/current-system

      # /bin/sh — Claude Code hook runner uses spawn('/bin/sh', ...) internally
      --symlink ${pkgs.bash}/bin/bash /bin/sh
      # /usr/bin/env — hook scripts use #!/usr/bin/env bash shebangs
      --symlink ${pkgs.coreutils}/bin/env /usr/bin/env

      # Home: empty tmpfs base, then selective mounts on top
      --tmpfs "$HOME"
    )

    # Working directory (after tmpfs $HOME so it's not masked)
    args+=(--bind "$(pwd)" "$(pwd)" --chdir "$(pwd)")

    # Git worktree layout (git bclone): worktree .git points at sibling ../.bare,
    # with shared ../.meta config. Bind them so git works from inside a worktree.
    worktree_parent="$(dirname "$(pwd)")"
    bind_rw "$worktree_parent/.bare"
    bind_rw "$worktree_parent/.git"
    bind_rw "$worktree_parent/.meta"

    # Read-write home paths
    bind_rw "$HOME/.claude"
    bind_rw "$HOME/.cache/nix"
    bind_rw "$HOME/.cache/huggingface"
    bind_rw "$HOME/.cache/sccache"
    bind_rw "$HOME/.cargo"
    bind_rw "$HOME/Repos"
    bind_ro "$HOME/.local/share/gh"
    # tuicr-pane runs tuicr on the host; share its session store so
    # `tuicr review list/comments` inside the sandbox can see it.
    mkdir -p "$HOME/.local/share/tuicr"
    bind_rw "$HOME/.local/share/tuicr"

    # Claude config in $HOME root
    bind_rw "$HOME/.claude.json"

    # Read-only home paths
    bind_ro "$HOME/.nix-profile"
    bind_ro "$HOME/.local/state/nix"
    bind_ro "$HOME/.config/claude-rules"
    bind_ro "$HOME/.config/claude-agents"
    bind_ro "$HOME/.config/nix-darwin"
    bind_ro "$HOME/.config/git"
    bind_ro "$HOME/.config/glab-cli"
    bind_ro "$HOME/.config/direnv"
    # SSH: copy config files so they're owned by current user (nix store files
    # are root-owned, which appears as nobody in the user namespace — OpenSSH rejects that)
    ssh_tmp="$(mktemp -d)"
    [[ -e "$HOME/.ssh/config" ]] && cp "$HOME/.ssh/config" "$ssh_tmp/config" && chmod 600 "$ssh_tmp/config"
    [[ -e "$HOME/.ssh/known_hosts" ]] && cp "$HOME/.ssh/known_hosts" "$ssh_tmp/known_hosts" && chmod 644 "$ssh_tmp/known_hosts"
    [[ -d "$HOME/.ssh/agent" ]] && args+=(--bind "$HOME/.ssh/agent" "$HOME/.ssh/agent")
    [[ -e "$ssh_tmp/config" ]] && args+=(--ro-bind "$ssh_tmp/config" "$HOME/.ssh/config")
    [[ -e "$ssh_tmp/known_hosts" ]] && args+=(--ro-bind "$ssh_tmp/known_hosts" "$HOME/.ssh/known_hosts")
    bind_ro "$HOME/.envrc"

    # SSH agent
    if [[ -n "''${SSH_AUTH_SOCK:-}" ]] && [[ -S "$SSH_AUTH_SOCK" ]]; then
      # may be the ~/.ssh/agent/current symlink; bind the socket it targets
      sock="$(readlink -f "$SSH_AUTH_SOCK")"
      args+=(--bind "$sock" "$sock")
    fi

    # tuicr-pane request fifo; the host end can only open a tuicr split.
    if [[ -n "''${TUICR_BROKER:-}" ]]; then
      args+=(--bind "$TUICR_BROKER" "$TUICR_BROKER")
    fi

    # D-Bus for gh keyring (Secret Service API)
    dbus_sock="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus"
    if [[ -S "$dbus_sock" ]]; then
      args+=(--bind "$dbus_sock" "$dbus_sock")
      args+=(--setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$dbus_sock")
    fi

    # Environment
    args+=(
      --setenv HOME "$HOME"
      --setenv USER "''${USER:-$(id -un)}"
      --setenv TERM "''${TERM:-xterm-256color}"
      --setenv PATH "${cargoIdle}/bin:''${PATH}"
      --setenv SHELL "''${SHELL:-/bin/sh}"
      --setenv CLAUDE_CODE_SHELL_PREFIX "${shellNice}"
    )
    for var in LANG LC_ALL SSH_AUTH_SOCK \
               TUICR_BROKER \
               XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME \
               ${lib.concatStringsSep " " sandboxShared.sharedEnvNames}; do
      pass_env "$var"
    done

    exec "''${launcher[@]}" ${bwrap} "''${args[@]}" ${claude} "$@"
  '';

  codexLinux = pkgs.writeShellScriptBin "codex-sandboxed" ''
    bind_ro() { [[ -e "$1" ]] && args+=(--ro-bind "$1" "$1"); }
    bind_rw() { [[ -e "$1" ]] && args+=(--bind "$1" "$1"); }
    pass_env() { [[ -n "''${!1:-}" ]] && args+=(--setenv "$1" "''${!1}"); }

    # Pre-load secrets before sandbox
    ${sandboxShared.secretPreload}
    ${sandboxShared.ghTokenPreload}
    ${buildJobs}
    ${agentScope}
    CODEX_SANDBOX=1
    export CODEX_SANDBOX
    CARGO_NET_GIT_FETCH_WITH_CLI=true
    export CARGO_NET_GIT_FETCH_WITH_CLI
    LIBCLANG_PATH="${pkgs.libclang.lib}/lib"
    export LIBCLANG_PATH
    # Own sccache server per sandbox (socket on the private /tmp): a host
    # server would run sandbox-supplied compiler args outside bwrap.
    SCCACHE_SERVER_UDS=/tmp/sccache.sock
    export SCCACHE_SERVER_UDS

    mkdir -p "$HOME/.codex" "$HOME/.cache/nix" "$HOME/.cache/huggingface" "$HOME/.cache/sccache" "$HOME/.ferrex"

    args=(
      --unshare-ipc
      --unshare-pid
      --unshare-uts
      --unshare-cgroup
      --die-with-parent
      --clearenv

      --dev /dev
      --proc /proc
      --tmpfs /tmp

      # Nix store (ro) + daemon socket (rw for connect())
      --ro-bind /nix /nix
      --bind /nix/var/nix/daemon-socket /nix/var/nix/daemon-socket

      # System config (selective — avoid exposing all of /etc)
      --ro-bind /etc/resolv.conf /etc/resolv.conf
      --ro-bind /etc/ssl /etc/ssl
      --ro-bind /etc/hosts /etc/hosts
      --ro-bind /etc/passwd /etc/passwd
      --ro-bind /etc/group /etc/group
      --ro-bind /etc/nix /etc/nix
      --ro-bind /etc/static /etc/static
      --ro-bind /etc/profiles /etc/profiles
      --ro-bind /run/current-system /run/current-system

      # /bin/sh and /usr/bin/env for scripts spawned by tools.
      --symlink ${pkgs.bash}/bin/bash /bin/sh
      --symlink ${pkgs.coreutils}/bin/env /usr/bin/env

      # Home: empty tmpfs base, then selective mounts on top
      --tmpfs "$HOME"
    )

    # Working directory (after tmpfs $HOME so it's not masked)
    args+=(--bind "$(pwd)" "$(pwd)" --chdir "$(pwd)")

    # Read-write home paths
    bind_rw "$HOME/.codex"
    bind_rw "$HOME/.cache/nix"
    bind_rw "$HOME/.cache/huggingface"
    bind_rw "$HOME/.cache/sccache"
    bind_rw "$HOME/.cargo"
    bind_rw "$HOME/.ferrex"
    bind_rw "$HOME/Repos"
    bind_ro "$HOME/.local/share/gh"

    # Read-only home paths
    bind_ro "$HOME/.nix-profile"
    bind_ro "$HOME/.local/state/nix"
    bind_ro "$HOME/.config/nix-darwin"
    bind_ro "$HOME/.config/git"
    bind_ro "$HOME/.config/glab-cli"
    bind_ro "$HOME/.config/direnv"
    # SSH: copy config files so they're owned by current user (nix store files
    # are root-owned, which appears as nobody in the user namespace — OpenSSH rejects that)
    ssh_tmp="$(mktemp -d)"
    [[ -e "$HOME/.ssh/config" ]] && cp "$HOME/.ssh/config" "$ssh_tmp/config" && chmod 600 "$ssh_tmp/config"
    [[ -e "$HOME/.ssh/known_hosts" ]] && cp "$HOME/.ssh/known_hosts" "$ssh_tmp/known_hosts" && chmod 644 "$ssh_tmp/known_hosts"
    [[ -d "$HOME/.ssh/agent" ]] && args+=(--bind "$HOME/.ssh/agent" "$HOME/.ssh/agent")
    [[ -e "$ssh_tmp/config" ]] && args+=(--ro-bind "$ssh_tmp/config" "$HOME/.ssh/config")
    [[ -e "$ssh_tmp/known_hosts" ]] && args+=(--ro-bind "$ssh_tmp/known_hosts" "$HOME/.ssh/known_hosts")
    bind_ro "$HOME/.envrc"

    # SSH agent
    if [[ -n "''${SSH_AUTH_SOCK:-}" ]] && [[ -S "$SSH_AUTH_SOCK" ]]; then
      # may be the ~/.ssh/agent/current symlink; bind the socket it targets
      sock="$(readlink -f "$SSH_AUTH_SOCK")"
      args+=(--bind "$sock" "$sock")
    fi

    # D-Bus for gh keyring (Secret Service API)
    dbus_sock="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus"
    if [[ -S "$dbus_sock" ]]; then
      args+=(--bind "$dbus_sock" "$dbus_sock")
      args+=(--setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$dbus_sock")
    fi

    # Environment
    args+=(
      --setenv HOME "$HOME"
      --setenv USER "''${USER:-$(id -un)}"
      --setenv TERM "''${TERM:-xterm-256color}"
      --setenv PATH "${cargoIdle}/bin:''${PATH}"
      --setenv SHELL "''${SHELL:-/bin/sh}"
    )
    for var in LANG LC_ALL SSH_AUTH_SOCK \
               XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME \
               ${lib.concatStringsSep " " sandboxShared.sharedEnvNames}; do
      pass_env "$var"
    done

    exec "''${launcher[@]}" ${bwrap} "''${args[@]}" ${codex} "$@"
  '';

  # Passthrough wrappers when custom.claude.sandbox = false (bwrap can't nest).
  claudePlain = pkgs.writeShellScriptBin "claude-sandboxed" ''exec ${claude} "$@"'';
  codexPlain = pkgs.writeShellScriptBin "codex-sandboxed" ''exec ${codex} "$@"'';
in {
  config.systemd.user.slices.agents = lib.mkIf cfg.claude.sandbox {
    Unit.Description = "Sandboxed coding agents";
    Slice = {
      MemoryHigh = "9G";
      # Keeps the agents' working set (TUIs included) from being reclaimed
      # first whenever the host session needs memory.
      MemoryLow = "1G";
      MemorySwapMax = lib.mkIf (cfg.claude.agentLimits.swapMax != null) cfg.claude.agentLimits.swapMax;
      # Low but not idle: "idle" also starved the agent TUIs inside the slice.
      # Builds are demoted per process by the cargo shim instead. IOWeight is
      # left at the default: a low weight stalled the TUIs' swap-ins far more
      # than it slowed the builds.
      CPUWeight = 20;
    };
  };

  config.custom.sandboxedPackages = lib.mkMerge [
    (lib.mkIf cfg.claude.enable {
      claude =
        if cfg.claude.sandbox
        then claudeLinux
        else claudePlain;
    })
    (lib.mkIf cfg.codex.enable {
      codex =
        if cfg.claude.sandbox
        then codexLinux
        else codexPlain;
    })
  ];
}
