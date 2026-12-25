{
  pkgs,
  config,
  lib,
  ...
}: {
  programs = {
    ripgrep.enable = true;
    fd.enable = true;
    bat.enable = true;

    tealdeer = {
      enable = true;
      settings.updates.auto_update = true;
    };

    nix-index = {
      enable = true;
      enableZshIntegration = true;
    };

    jq.enable = true;

    yazi = {
      enable = true;
      enableZshIntegration = true;
      shellWrapperName = "y";
    };

    eza = {
      enable = true;
      enableZshIntegration = true;
    };

    zoxide = {
      enable = true;
      enableZshIntegration = true;
    };

    carapace = {
      enable = true;
      enableZshIntegration = true;
    };

    direnv = {
      enable = true;
      enableZshIntegration = true;
      nix-direnv.enable = true;
      config.global.hide_env_diff = true;
      # Link project-scoped Claude agents on entry to every direnv project, so
      # an .envrc need not opt in per repo. Detection is depth-bounded and a
      # non-matching project links nothing and leaves no directory behind, so
      # this is a no-op everywhere the agents do not apply. See
      # claude/direnv-agents.sh; `use claude_agents <name>` still forces one.
      stdlib = ''
        use_claude_agents
      '';
    };

    atuin = {
      enable = true;
      enableZshIntegration = true;
      settings = {
        search_mode = "fuzzy";
        filter_mode = "host";
        style = "compact";
        show_preview = true;
        max_preview_height = 4;
        enter_accept = true;
      };
    };

    fzf = {
      enable = true;
      enableZshIntegration = true;
      defaultCommand = "fd --type f --hidden --follow --exclude .git";
      fileWidget.command = "fd --type f --hidden --follow --exclude .git";
      # Atuin owns Ctrl-R; disable fzf's history widget to avoid the clash.
      historyWidget.command = "";
    };

    starship = {
      enable = true;
      enableZshIntegration = true;
      settings = {
        format = ''
          $directory$git_branch$git_state$git_status$cmd_duration$line_break$character
        '';

        directory = {
          format = "[$path]($style)[$read_only]($read_only_style) ";
          style = "bold blue";
          truncation_length = 3;
          truncate_to_repo = true;
          read_only = " 🔒";
          read_only_style = "red";
        };

        character = {
          success_symbol = "[❯](bold green)";
          error_symbol = "[❯](bold red)";
          vimcmd_symbol = "[❮](bold cyan)";
        };

        git_branch = {
          format = "[ $branch]($style)";
          style = "bold cyan";
        };

        git_status = {
          format = "[$all_status$ahead_behind]($style)";
          conflicted = "⚔️ ";
          ahead = "⇡$count";
          behind = "⇣$count";
          diverged = "⇕⇡$ahead_count⇣$behind_count";
          untracked = "🆕$count";
          stashed = "📦$count";
          modified = "📝$count";
          staged = "✅$count";
          renamed = "🔄$count";
          deleted = "🗑️ $count";
          style = "bold yellow";
        };

        git_state = {
          format = ''\([$state( $progress_current/$progress_total)]($style)\) '';
          style = "bold yellow";
        };

        cmd_duration = {
          format = "[⏱️ $duration]($style) ";
          style = "bold yellow";
          min_time = 2000;
        };
      };
    };

    zsh = {
      enable = true;
      enableCompletion = true;
      autosuggestion = {
        enable = true;
        highlight = "fg=#939f91,bold";
      };
      syntaxHighlighting.enable = true;
      history = {
        size = 50000;
        save = 50000;
        ignoreDups = true;
        ignoreSpace = true;
        share = true;
        extended = true;
        expireDuplicatesFirst = true;
      };
      shellAliases =
        {
          t = "y";
          g = "lazygit";
          ls = "eza -a";
          e = "nvim";
          b = "btop";
          x = "exit";
          rv = "tuicr";
          # Skips pre-push hooks.
          gpp = "git push --no-verify";
          mcp-scan = "${lib.getExe pkgs.uv} tool run mcp-scan@latest";
          init-solana = "nix flake init -t github:vaporif/nix-devshells#solana";
          init-rust = "nix flake init -t github:vaporif/nix-devshells#rust";
        }
        // lib.optionalAttrs config.custom.codex.enable {
          o = "codex-sandboxed --dangerously-bypass-approvals-and-sandbox";
          "or" = "codex-sandboxed resume --dangerously-bypass-approvals-and-sandbox";
          ox = "codex-sandboxed exec";
        };
      initContent =
        ''
          ulimit -Sn 4096
          ulimit -Sl unlimited

          # A thread pool per prompt costs more than the git work it splits up.
          export STARSHIP_NUM_THREADS=1

          # Hook widgets once, not on every prompt: all plugins load from .zshrc.
          # After adding a widget by hand, run _zsh_autosuggest_bind_widgets.
          ZSH_AUTOSUGGEST_MANUAL_REBIND=1

          # Only set sensitive vars outside agent sandboxes
          if [[ -z "''${CLAUDE_SANDBOX:-}" && -z "''${CODEX_SANDBOX:-}" ]]; then
            export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/key.txt"
          fi

          bindkey '^F' fzf-file-widget
          bindkey -r '^T'

          # Command state for the tmux status bar, kept apart from Claude's
          # glyphs: Claude renames the window, this sets a window option (@sh)
          # that the status format reads. Done/error only stick for commands
          # that ran 10s+, so quick ones never flash. Interactive programs are
          # skipped, since "running" would just mean "open". A running command
          # that goes quiet trips monitor-silence, which the format shows as
          # possibly waiting for input. `exit` is skipped because no prompt
          # follows to clear its state, so a closed split would leave it behind.
          if [[ -n "''${TMUX:-}" && -n "''${TMUX_PANE:-}" ]]; then
            zmodload zsh/datetime
            typeset -g _sh_started=0
            typeset -ga _sh_interactive=(
              nvim vim vi less man more htop btop top watch fzf
              a ar claude claude-sandboxed o or ox codex codex-sandboxed
              weechat yazi lazygit tig ssh mosh tmux exit
            )

            _sh_preexec() {
              # Arrays, since [1] on a nested (z) split of a single word is
              # that word's first letter.
              local -a typed=(''${(z)1}) expanded=(''${(z)2})
              if (( ''${_sh_interactive[(Ie)$typed[1]]} || ''${_sh_interactive[(Ie)$expanded[1]]} )); then
                _sh_started=0
                tmux set -wu -t "$TMUX_PANE" @sh 2>/dev/null
                return
              fi
              _sh_started=$EPOCHSECONDS
              tmux set -w -t "$TMUX_PANE" @sh run \; set -w -t "$TMUX_PANE" monitor-silence 15 2>/dev/null
            }

            _sh_precmd() {
              local rc=$?
              (( _sh_started )) || return 0
              local took=$(( EPOCHSECONDS - _sh_started ))
              _sh_started=0
              local -a clear=(set -wu -t "$TMUX_PANE" monitor-silence)
              # 130 = Ctrl-C: you stopped it yourself, nothing to report.
              if (( took < 10 || rc == 130 )); then
                tmux set -wu -t "$TMUX_PANE" @sh \; "''${clear[@]}" 2>/dev/null
              elif (( rc )); then
                tmux set -w -t "$TMUX_PANE" @sh err \; "''${clear[@]}" 2>/dev/null
              else
                tmux set -w -t "$TMUX_PANE" @sh done \; "''${clear[@]}" 2>/dev/null
              fi
              return 0
            }

            # Branch plus uncommitted/unpushed marks for the tab name, read by
            # automatic-rename-format. Per pane, so splits can differ. git
            # status is slow in big repos, so the prompt doesn't wait for it:
            # zle calls _sh_branch_ready once the label arrives. The next
            # prompt drops a label still pending from the previous one.
            typeset -g _sh_branch_fd=""
            _sh_branch() {
              local fd=$_sh_branch_fd
              if [[ -n "$fd" ]]; then
                zle -F $fd
                exec {fd}<&-
              fi
              exec {_sh_branch_fd}< <(git-tab-label "$PWD" 2>/dev/null)
              zle -F $_sh_branch_fd _sh_branch_ready
              return 0
            }

            _sh_branch_ready() {
              local fd=$1 label=""
              IFS= read -r label <&$fd
              zle -F $fd
              exec {fd}<&-
              _sh_branch_fd=""
              tmux set -p -t "$TMUX_PANE" @branch "$label" 2>/dev/null
              return 0
            }

            autoload -Uz add-zsh-hook
            add-zsh-hook preexec _sh_preexec
            add-zsh-hook precmd _sh_precmd
            add-zsh-hook precmd _sh_branch
          fi
        ''
        + lib.optionalString config.custom.claude.enable (let
          # Resolved through PATH, not a baked-in store path: a shell that has
          # been open across a `just switch` would otherwise keep launching the
          # version that was current when it started.
          claude = "claude-sandboxed --dangerously-skip-permissions --model opus";
        in
          if config.custom.claude.tabState.enable
          then ''

            # A hard exit (crash, killed pane, dropped ssh) never fires the
            # SessionEnd hook that clears the tab-state glyph, so the launching
            # shell clears it too — `always` runs even on a signal.
            claude-tab-reset() {
              [[ -n "''${TMUX:-}" ]] || return 0
              tmux set -wu automatic-rename 2>/dev/null
              tmux select-pane -T "" 2>/dev/null
              return 0
            }

            a() {
              {
                ${claude} "$@"
              } always {
                claude-tab-reset
              }
            }

            ar() { a --resume "$@" }
          ''
          else ''

            a() { ${claude} "$@" }
            ar() { a --resume "$@" }
          '')
        + lib.optionalString config.custom.gitlab.enable ''

          if [[ -z "''${CLAUDE_SANDBOX:-}" && -z "''${CODEX_SANDBOX:-}" && -r /run/secrets/gitlab-token && -r /run/secrets/gitlab-api-url ]]; then
            export GITLAB_TOKEN="$(cat /run/secrets/gitlab-token)"
            GITLAB_HOST="$(cat /run/secrets/gitlab-api-url)"
            export GITLAB_HOST="''${GITLAB_HOST%/api/v4}"
          fi
        ''
        + lib.optionalString config.custom.tmux.autoAttach ''

          # Persistent session: on an interactive SSH login, replace the shell
          # with a tmux session. Keeps the shell and running programs alive
          # across disconnects and terminal close. Each login joins `main`'s
          # session *group* rather than attaching to `main`, so a second login
          # gets its own current window instead of dragging the first around.
          if [[ -n "''${SSH_TTY:-}" && -z "''${TMUX:-}" ]] && command -v tmux >/dev/null; then
            tmux new-session -d -s main 2>/dev/null || true
            exec tmux new-session -t main \; set-option destroy-unattached on
          fi
        '';
    };
  };
}
