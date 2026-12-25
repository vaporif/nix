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

  # Runs its arguments in agentbuilds.slice, which has its own memory limit.
  # Going over MemoryHigh stalls every process in the slice, so work sharing
  # agents.slice with the TUIs froze them too. Falls back to running in place
  # when the user manager is unreachable; the probe is what makes that safe,
  # since a failed `systemd-run` never reaches the command.
  buildScope = pkgs.writeShellScript "agent-build-scope" ''
    if [[ -z "''${AGENT_BUILD_SCOPE:-}" ]]; then
      scope=(${lib.getExe' pkgs.systemd "systemd-run"} --user --scope --quiet --collect --slice=agentbuilds.slice -p OOMPolicy=continue --)
      if ${lib.getExe' pkgs.coreutils "timeout"} 5 "''${scope[@]}" ${lib.getExe' pkgs.coreutils "true"} </dev/null &>/dev/null; then
        export AGENT_BUILD_SCOPE=1
        exec "''${scope[@]}" "$@"
      fi
    fi
    exec "$@"
  '';

  # Prepended to the sandbox PATH. Three jobs:
  # - Everything cargo starts runs in agentbuilds.slice. Claude's Bash calls
  #   are already there (see shellNice); this covers Codex.
  # - SCHED_IDLE is inherited, so rustc, build scripts and their cc1plus all
  #   yield to the agent's own TUI. Putting the whole slice at idle instead
  #   starved the TUI along with its builds.
  # - Compiling commands take one of `cargoSlots` locks shared by every
  #   sandbox. CARGO_BUILD_JOBS is per cargo, so without this a dozen cargos
  #   fill agentbuilds.slice and none of them makes progress.
  cargoSlots = 2;
  cargoShim = pkgs.writeShellScriptBin "cargo" ''
    self="$(readlink -f "$0")"
    real=
    while IFS= read -r candidate; do
      [[ "$(readlink -f "$candidate")" == "$self" ]] && continue
      real="$candidate"
      break
    done < <(type -ap cargo)
    if [[ -z "$real" ]]; then
      echo "cargo: not found on PATH" >&2
      exit 127
    fi
    run=(${buildScope} ${lib.getExe' pkgs.util-linux "chrt"} --idle 0 "$real" "$@")

    subcommand=
    skip=
    for arg in "$@"; do
      if [[ -n "$skip" ]]; then
        skip=
        continue
      fi
      case "$arg" in
        --config | --color | -C | -Z) skip=1 ;;
        -* | +*) ;;
        *)
          subcommand="$arg"
          break
          ;;
      esac
    done

    # `run` (and aliases of it, like xtask) takes no slot: it can be a server
    # that never exits. Cargos it starts through PATH still take their own.
    case "$subcommand" in
      b | build | c | check | t | test | bench | d | doc | clippy | fix | \
        rustc | rustdoc | install | nextest | llvm-cov | miri | mutants) ;;
      *) exec "''${run[@]}" ;;
    esac

    # A cargo below a slot holder must not wait for a second slot.
    slots="$HOME/.cache/agent-cargo-slots"
    if [[ -n "''${AGENT_CARGO_SLOT:-}" || ! -d "$slots" ]]; then
      exec "''${run[@]}"
    fi

    waiting=
    while true; do
      for ((i = 1; i <= ${toString cargoSlots}; i++)); do
        exec {lock}>"$slots/$i" || exec "''${run[@]}"
        if ${lib.getExe' pkgs.util-linux "flock"} --nonblock "$lock"; then
          # The lock lives in this shell and is closed for cargo: a daemon
          # started by the build (sccache) would otherwise hold it forever.
          AGENT_CARGO_SLOT="$i" "''${run[@]}" {lock}>&-
          exit
        fi
        exec {lock}>&-
      done
      if [[ -z "$waiting" ]]; then
        echo "cargo: waiting for one of ${toString cargoSlots} build slots shared by all agent sandboxes" >&2
        waiting=1
      fi
      ${lib.getExe' pkgs.coreutils "sleep"} 1
    done
  '';

  # `nix develop -c just ...` reaches cargo without any bash in between, so
  # run the command through one to have BASH_ENV applied.
  nixShim = pkgs.writeShellScriptBin "nix" ''
    self="$(readlink -f "$0")"
    args=("$@")
    if [[ "''${1:-}" == develop ]]; then
      for ((i = 1; i < $#; i++)); do
        case "''${args[i]}" in
          -c | --command)
            args=("''${args[@]:0:i+1}" ${lib.getExe pkgs.bash} -c 'exec "$@"' bash "''${args[@]:i+1}")
            break
            ;;
        esac
      done
    fi
    while IFS= read -r candidate; do
      [[ "$(readlink -f "$candidate")" == "$self" ]] && continue
      exec "$candidate" "''${args[@]}"
    done < <(type -ap nix)
    echo "nix: not found on PATH" >&2
    exit 127
  '';

  agentShims = pkgs.symlinkJoin {
    name = "agent-shims";
    paths = [cargoShim nixShim];
  };

  # Dev shells prepend their toolchain to PATH, which hides the shims. Every
  # non-interactive bash sources this and puts them back in front.
  shimEnv = pkgs.writeText "agent-shim-env" ''
    case "$PATH" in
      ${agentShims}/bin:*) ;;
      *) PATH="${agentShims}/bin:$PATH" ;;
    esac
  '';

  # Claude Code runs every Bash tool call, hook and stdio MCP server as
  # `$CLAUDE_CODE_SHELL_PREFIX '<command line>'`. Niceness is inherited, so
  # ast-grep, test runners and anything else an agent starts lose each CPU to
  # the TUIs instead of starving them. ionice is left out: the VM's disks use
  # the `none` scheduler, which ignores it.
  #
  # Bash tool calls, recognized by the shell snapshot they source, also move to
  # agentbuilds.slice. Hooks and MCP servers stay: Claude blocks on those.
  shellNice = pkgs.writeShellScript "claude-shell-nice" ''
    run=(${lib.getExe' pkgs.coreutils "nice"} -n 10 ${lib.getExe pkgs.bash} -c "$1")
    case "$1" in
      */shell-snapshots/*) exec ${buildScope} "''${run[@]}" ;;
    esac
    exec "''${run[@]}"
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

    mkdir -p "$HOME/.claude" "$HOME/.cache/nix" "$HOME/.cache/huggingface" "$HOME/.cache/sccache" "$HOME/.cache/agent-cargo-slots"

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
    bind_rw "$HOME/.cache/agent-cargo-slots"
    bind_rw "$HOME/.cargo"
    bind_rw "$HOME/repos"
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
    # Known gap: this is the whole user bus, so an agent can also ask systemd to
    # start processes outside the sandbox. buildScope relies on that access; if
    # it is closed, builds still run but share the limit of agents.slice again.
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
      --setenv PATH "${agentShims}/bin:''${PATH}"
      --setenv BASH_ENV "${shimEnv}"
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

    mkdir -p "$HOME/.codex" "$HOME/.cache/nix" "$HOME/.cache/huggingface" "$HOME/.cache/sccache" "$HOME/.cache/agent-cargo-slots" "$HOME/.ferrex"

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
    bind_rw "$HOME/.cache/agent-cargo-slots"
    bind_rw "$HOME/.cargo"
    bind_rw "$HOME/.ferrex"
    bind_rw "$HOME/repos"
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
    # Known gap: also a way out of the sandbox, see claudeLinux.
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
      --setenv PATH "${agentShims}/bin:''${PATH}"
      --setenv BASH_ENV "${shimEnv}"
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
  config.systemd.user.slices = lib.mkIf cfg.claude.sandbox {
    agents = {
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

    # A sibling of agents.slice, not a child (which "agents-builds" would be): a
    # parent over its MemoryHigh stalls the children too.
    agentbuilds = {
      Unit.Description = "Commands and builds started by sandboxed agents";
      Slice = {
        MemoryHigh = "7G";
        # Backstop: past this the kernel kills one process in the slice, rather
        # than leaving builds that cannot fit stalled forever.
        MemoryMax = "9G";
        MemorySwapMax = lib.mkIf (cfg.claude.agentLimits.swapMax != null) cfg.claude.agentLimits.swapMax;
        # Below agents.slice, so the TUIs win the CPU.
        CPUWeight = 5;
      };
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
