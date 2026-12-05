{
  lib,
  config,
  ...
}: let
  yaziBookmark = lib.types.submodule {
    options = {
      key = lib.mkOption {
        type = lib.types.str;
        description = "Second key pressed after 'b' to trigger the cd.";
      };
      path = lib.mkOption {
        type = lib.types.str;
        description = "Directory to cd into.";
      };
      desc = lib.mkOption {
        type = lib.types.str;
        description = "Keymap description shown in yazi.";
      };
    };
  };
  llmContentEntry = lib.types.submodule {
    options = {
      source = lib.mkOption {
        type = lib.types.either lib.types.path lib.types.str;
        description = "Path (literal or store-path string) to the content.";
      };
      kind = lib.mkOption {
        type = lib.types.enum ["file" "directory"];
        default = "file";
        description = "'file' = single markdown file. 'directory' = multi-file content tree (e.g. SKILL.md plus helpers).";
      };
    };
  };
in {
  options.custom = {
    homeDir = lib.mkOption {
      type = lib.types.str;
      description = "Home directory path, derived from user and system";
    };
    user = lib.mkOption {
      type = lib.types.str;
      description = "Primary username";
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      description = "Machine hostname, used as flake output key";
    };
    system = lib.mkOption {
      type = lib.types.enum ["aarch64-darwin" "aarch64-linux" "x86_64-linux"];
      description = "System architecture";
    };
    configPath = lib.mkOption {
      type = lib.types.str;
      description = "Absolute path to this repo on the host";
    };
    yaziBookmarks = lib.mkOption {
      type = lib.types.listOf yaziBookmark;
      description = "Yazi 'b'-prefixed directory bookmarks (cd hotkeys). Set per host.";
    };
    timezone = lib.mkOption {
      type = lib.types.str;
      default = "UTC";
      description = "System timezone";
    };
    sshAgent = lib.mkOption {
      type = lib.types.enum ["" "secretive"];
      default = "";
      description = "SSH agent type: 'secretive' for macOS Secretive.app, empty otherwise";
    };
    utmHostIp = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "IP of UTM VM for SSH config (macOS only)";
    };
    hostGatewayIp = lib.mkOption {
      type = lib.types.str;
      default = "192.168.64.1";
      description = "IP of the host Mac as seen from a NixOS guest VM. Default is UTM's shared-network gateway address; override per host for other hypervisors (e.g. VMware Fusion).";
    };
    git = {
      name = lib.mkOption {
        type = lib.types.str;
        description = "Git author name";
      };
      email = lib.mkOption {
        type = lib.types.str;
        description = "Git author email";
      };
      signingKey = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "SSH public key for git commit signing";
      };
    };
    cachix = {
      name = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Cachix cache name";
      };
      publicKey = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Cachix cache public key";
      };
    };
    lspPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [];
      description = "Shared LSP packages for neovim and MCP servers";
    };
    sandboxedPackages = lib.mkOption {
      type = lib.types.attrsOf lib.types.package;
      default = {};
      description = "Sandboxed CLI wrappers, set per platform by home/{darwin,linux}/sandboxed.nix. Each wrapper's binary is named `<attr>-sandboxed` and goes on PATH, so shell shorthands invoke it by name rather than by store path.";
    };
    secrets =
      {
        enable = lib.mkEnableOption "sops-managed secrets";
      }
      // lib.genAttrs
      (import ./secrets.nix lib).all
      (name:
        lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Path to ${name} secret file. null when sops is not configured.";
        });

    neovim.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Neovim with all configs/lsp/etc";
    };

    claude = {
      enable = lib.mkEnableOption "Claude Code (CLI, plugins, settings, security, sandbox, aliases, MCP integration)";
      bashGuard.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Bash-command validation hook (the parry guard) that intercepts Bash tool calls. Disabled by default; enable per host to turn on command interception.";
      };
      sandbox = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Wrap the claude/codex CLIs in a bubblewrap sandbox (Linux only). Disable per host where bwrap can't run (e.g. an unprivileged container, since bwrap can't nest in rootless podman) to fall back to the plain CLI.";
      };
      tabState.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Write a state glyph into the terminal tab title from Claude Code hooks (working / waiting on you / done), so a background tab shows what that session needs. Takes the tab title over from Claude's own topic title.";
      };
      extraDisabledPlugins = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        example = ["rust-analyzer-lsp"];
        description = "Nix-managed Claude Code plugins to keep installed but disabled on this host, on top of the shared disabled list in claude/home/plugins.nix";
      };
      sharedMcp.enable = lib.mkEnableOption "one shared HTTP daemon (systemd user service, Linux only) for the nixos and context7 MCP servers, in place of a stdio copy per Claude Code instance. Codex keeps stdio";
      agentLimits = {
        swapMax = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "2G";
          description = "MemorySwapMax for agents.slice (Linux only). Without it MemoryHigh just pushes agents into swap and the whole box thrashes; with it an overloaded slice gets OOM-killed instead. null leaves swap uncapped.";
        };
        maxTeammates = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
          example = 3;
          description = "Refuse to spawn an agent-team teammate once this many are alive (PreToolUse hook on Agent; CLAUDE_MAX_TEAMMATES overrides at runtime). Per team inside the Linux sandbox, box-wide elsewhere. null disables the hook.";
        };
      };
    };
    tmux.autoAttach = lib.mkEnableOption "auto-attach to a persistent tmux session on interactive SSH logins, keeping the shell and running programs alive across disconnects (e.g. the work VM)";
    github.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "The GitHub MCP server for Claude Code, Claude Desktop and Codex. Off on the work VM, which lives on GitLab";
    };
    gitlab.enable = lib.mkEnableOption "GitLab integration (work VM only): the read-only GitLab MCP server and gitlab.nvim for in-editor merge-request review. Both read the API URL and token from the gitlab-api-url and gitlab-token sops secrets";
    mattermost.enable = lib.mkEnableOption "Mattermost in the terminal (work VM only): a matterircd user service bridging to IRC on localhost, and a weechat that logs into it. Reads host and access token from the mattermost-host and mattermost-token sops secrets (SAML-only server, so no password login); username and team come from the API";
    workSsh.enable = lib.mkEnableOption "the work SSH host blocks (bastion + ProxyJump hosts; work VM only). The ssh_config snippet lives in the ssh-work-config sops secret and is pulled in with Include, so work IPs stay out of the nix source";
    autotrash = {
      minFreeGB = lib.mkOption {
        type = lib.types.ints.positive;
        default = 50;
        description = "Hourly autotrash purges the oldest trashed files until at least this much disk is free (Linux only).";
      };
      maxAgeDays = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = "Hourly autotrash also deletes anything trashed longer ago than this, regardless of free space (Linux only).";
      };
    };
    qdrant.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Qdrant-backed ferrex memory stack: the qdrant launchd agent on macOS plus the ferrex MCP server on every host. Disabled by default after the ferrex WAL OOM; enable per host once the leak is resolved.";
    };
    stateVersion = lib.mkOption {
      type = lib.types.str;
      default = "25.11";
      description = "NixOS system.stateVersion — the release this host was first installed with. Set per host and NEVER change it after install. (NixOS hosts only.)";
    };
    sshAuthorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = "Extra SSH public keys authorized to log in as the user, in addition to the git signing key. Set per host (e.g. the work laptop's key on work-nixos).";
    };
    codex = {
      enable = lib.mkEnableOption "Codex CLI (CLI, settings, skills, agents, aliases, MCP integration)";
      trustedRepoNames = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "Directory names under custom.homeDir/Repos to trust in Codex config.toml.";
      };
    };

    llm = {
      skills = lib.mkOption {
        type = lib.types.attrsOf llmContentEntry;
        default = {};
        description = "Tool-neutral skill content. Per-client consumers (claude, codex, gemini) read this and deliver to their own paths.";
      };
      agents = lib.mkOption {
        type = lib.types.attrsOf llmContentEntry;
        default = {};
        description = "Tool-neutral agent content.";
      };
      commands = lib.mkOption {
        type = lib.types.attrsOf llmContentEntry;
        default = {};
        description = "Tool-neutral slash-command content.";
      };
      rules = lib.mkOption {
        type = lib.types.attrsOf llmContentEntry;
        default = {};
        description = "Tool-neutral language/usage rules.";
      };
      mcpServers = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = {};
        description = "Tool-neutral MCP server definitions. Per-client configs (claude desktop/code, codex, gemini) read this and transform.";
      };
    };
  };

  config.custom = {
    # mkDefault so a host profile can override (e.g. the container sets /root).
    homeDir = lib.mkDefault (
      if lib.hasSuffix "darwin" config.custom.system
      then "/Users/${config.custom.user}"
      else "/home/${config.custom.user}"
    );

    # Populate /run/secrets paths when sops is enabled; otherwise leave
    # everything null. Consumers gate on the value (see modules/nix.nix etc).
    # Lives here, not in modules/sops.nix, because both system and HM modules
    # consume custom.secrets.* and only options.nix is in both scopes.
    secrets = lib.mkIf config.custom.secrets.enable (
      lib.genAttrs (import ./secrets.nix lib).available (name: "/run/secrets/${name}")
    );
  };
}
