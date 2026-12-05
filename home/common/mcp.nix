{
  config,
  pkgs,
  lib,
  inputs,
  ...
}: let
  cfg = config.custom;
  homeDir = config.home.homeDirectory;

  mcp-nixos-package = pkgs.mcp-nixos;

  ferrex-package = inputs.ferrex.packages.${pkgs.stdenv.hostPlatform.system}.default;

  youtube-mcp-package = inputs.mcp-youtube.packages.${pkgs.stdenv.hostPlatform.system}.default;

  context7-mcp-package = inputs.mcp-servers-nix.packages.${pkgs.stdenv.hostPlatform.system}.context7-mcp;

  # github-mcp-server ships 85 tools and defaults to a 44-tool set; every one of
  # those names is spent in each session's prompt. Drop the `copilot` toolset,
  # then exclude the write tools that duplicate the git/gh CLI. push_files and
  # merge_pull_request stay: pushing and merging are allowed, and push_files
  # can't force-update a ref, so it doesn't route around the force-push deny
  # in claude/security. Yields 33 tools.
  githubToolsets = ["context" "repos" "issues" "pull_requests" "users"];
  githubExcludeTools = [
    "create_or_update_file"
    "delete_file"
    "create_branch"
    "create_repository"
    "fork_repository"
    "list_repository_collaborators"
    "list_issue_fields"
    "list_issue_types"
    "sub_issue_write"
  ];

  # Shared custom servers used by both Desktop and Code
  commonServers =
    {
      context7 = {
        command = "${pkgs.writeShellScript "context7-mcp-wrapper" ''
          ${lib.optionalString (cfg.secrets.context7-key != null) ''
            export CONTEXT7_API_KEY="''${CONTEXT7_API_KEY:-$(cat ${cfg.secrets.context7-key})}"
          ''}
          exec ${lib.getExe context7-mcp-package}
        ''}";
      };
      nixos = {
        command = lib.getExe mcp-nixos-package;
      };
    }
    // lib.optionalAttrs cfg.github.enable {
      github = {
        command = "${pkgs.writeShellScript "github-mcp-wrapper" ''
          export GITHUB_PERSONAL_ACCESS_TOKEN="''${GITHUB_PERSONAL_ACCESS_TOKEN:-$(${lib.getExe pkgs.gh} auth token)}"
          exec ${lib.getExe pkgs.github-mcp-server} stdio \
            --toolsets=${lib.concatStringsSep "," githubToolsets} \
            --exclude-tools=${lib.concatStringsSep "," githubExcludeTools}
        ''}";
      };
    }
    // lib.optionalAttrs cfg.qdrant.enable {
      ferrex = {
        command = "${pkgs.writeShellScript "ferrex-mcp-wrapper" ''
          export FERREX_LOG=debug
          export FERREX_LOG_FILE="${homeDir}/.ferrex/ferrex.log"
          exec ${lib.getExe' ferrex-package "ferrex"} \
            --qdrant-url "${
            if pkgs.stdenv.hostPlatform.isDarwin
            then "http://localhost:6334"
            else "http://${cfg.hostGatewayIp}:6334"
          }" \
            --db-path "${homeDir}/.ferrex/ferrex.db"
        ''}";
      };
    }
    // lib.optionalAttrs (cfg.secrets.tavily-key != null) {
      tavily = {
        command = "${pkgs.writeShellScript "tavily-mcp-wrapper" ''
          export TAVILY_API_KEY="''${TAVILY_API_KEY:-$(cat ${cfg.secrets.tavily-key})}"
          exec ${lib.getExe inputs.mcp-servers-nix.packages.${pkgs.stdenv.hostPlatform.system}.tavily-mcp}
        ''}";
      };
    }
    // lib.optionalAttrs (cfg.gitlab.enable && cfg.secrets.gitlab-token != null && cfg.secrets.gitlab-api-url != null) {
      gitlab = {
        command = "${pkgs.writeShellScript "gitlab-mcp-wrapper" ''
          export GITLAB_PERSONAL_ACCESS_TOKEN="''${GITLAB_PERSONAL_ACCESS_TOKEN:-$(cat ${cfg.secrets.gitlab-token})}"
          export GITLAB_API_URL="''${GITLAB_API_URL:-$(cat ${cfg.secrets.gitlab-api-url})}"
          export GITLAB_READ_ONLY_MODE=true
          exec ${lib.getExe pkgs.gitlab-mcp}
        ''}";
      };
    };

  # Desktop-only programs
  desktopOnlyPrograms = {
    # mcp-servers-nix pins the upstream monorepo at 2026.7.10, whose npm build
    # fails against this flake's nixpkgs (tsc cannot find @types/node, so
    # `process` is undefined). nixpkgs ships a newer, cached 2026.8.18 that
    # builds; use it until mcp-servers-nix bumps its pin.
    filesystem = {
      enable = true;
      package = pkgs.mcp-server-filesystem;
      args = [
        "${homeDir}/Documents"
        cfg.configPath
        "${homeDir}/.cargo"
        "${homeDir}/go"
        "/nix/store"
        "${homeDir}/.config"
        "${homeDir}/.local/share"
      ];
    };
    sequential-thinking = {
      enable = true;
      package = pkgs.mcp-server-sequential-thinking;
    };
    time = {
      enable = true;
      package = pkgs.mcp-server-time;
      args = ["--local-timezone" cfg.timezone];
    };
  };

  # Desktop-only custom servers
  desktopOnlyServers = lib.optionalAttrs (cfg.secrets.youtube-key != null) {
    youtube = {
      command = "${pkgs.writeShellScript "youtube-mcp-wrapper" ''
        export YOUTUBE_API_KEY="$(cat ${cfg.secrets.youtube-key})"
        exec ${lib.getExe youtube-mcp-package}
      ''}";
    };
  };

  # unity-mcp is intentionally NOT a stdio server here. Claude Code spawns stdio
  # MCP servers inside the macOS seatbelt sandbox, which denies reads of
  # ~/.unity-mcp (where Unity writes its instance status files), so stdio
  # discovery always found 0 instances. Instead it runs as a standalone HTTP
  # server (launchd agent in home/darwin/default.nix) that discovers instances
  # via the plugin's WebSocket hub — no filesystem scan, so the sandbox is
  # irrelevant. The enterprise managed-mcp.json has exclusive control over MCP
  # servers, so the HTTP entry is injected into the generated config below.

  # Claude Desktop: all servers
  desktopMcpConfig = {
    programs = desktopOnlyPrograms;
    settings.servers = commonServers // desktopOnlyServers;
  };

  # Claude Code: dev-focused servers only
  codeMcpConfig = {
    settings.servers = commonServers;
  };

  desktopMcpModule = inputs.mcp-servers-nix.lib.evalModule pkgs desktopMcpConfig;
  codeMcpModule = inputs.mcp-servers-nix.lib.evalModule pkgs codeMcpConfig;
  desktopMcpServersConfig = desktopMcpModule.config.configFile;

  # Each stdio server is a separate process per Claude instance (~100 MB for
  # nixos, ~80 MB for context7), all charged to agents.slice. With sharedMcp
  # they run once as user services outside the slice and every instance
  # connects over loopback.
  sharedMcp = pkgs.stdenv.hostPlatform.isLinux && cfg.claude.enable && cfg.claude.sharedMcp.enable;
  sharedMcpPorts = {
    nixos = 8811;
    context7 = 8812;
  };

  # context7's HTTP mode takes the API key per request rather than from its own
  # env, so the daemon holds no secret and each client sends its key. Inside
  # the sandbox the key arrives as CONTEXT7_API_KEY; /run/secrets is not bound.
  context7Headers = pkgs.writeShellScript "context7-mcp-headers" ''
    key="''${CONTEXT7_API_KEY:-${lib.optionalString (cfg.secrets.context7-key != null) "$(cat ${cfg.secrets.context7-key} 2>/dev/null)"}}"
    if [[ -n "$key" ]]; then
      ${lib.getExe pkgs.jq} -cn --arg k "$key" '{Authorization: ("Bearer " + $k)}'
    else
      echo '{}'
    fi
  '';

  # unity-mcp: launchd-managed standalone server on darwin (see the note
  # above); default port 8080, FastMCP serves the protocol at /mcp.
  codeMcpHttpOverrides =
    lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
      | .mcpServers["unity-mcp"] = {type: "http", url: "http://127.0.0.1:8080/mcp"}
    ''
    + lib.optionalString sharedMcp ''
      | .mcpServers.nixos = {type: "http", url: "http://127.0.0.1:${toString sharedMcpPorts.nixos}/mcp"}
      | .mcpServers.context7 = {type: "http", url: "http://127.0.0.1:${toString sharedMcpPorts.context7}/mcp", headersHelper: "${context7Headers}"}
    '';

  codeMcpServersConfig =
    if codeMcpHttpOverrides == ""
    then codeMcpModule.config.configFile
    else
      pkgs.runCommand "managed-mcp.json" {} ''
        ${lib.getExe pkgs.jq} '. ${codeMcpHttpOverrides}' ${codeMcpModule.config.configFile} > $out
      '';
  codexServerEnvVars = {
    tavily = ["TAVILY_API_KEY"];
    context7 = ["CONTEXT7_API_KEY"];
  };
  codexMcpServers = lib.mapAttrs (name: server:
    lib.filterAttrs (_: value: value != null && value != {}) {
      command = server.command or null;
      args = server.args or [];
      env = server.env or {};
      env_vars = codexServerEnvVars.${name} or [];
    })
  codeMcpModule.config.settings.servers;
in {
  options.custom = {
    desktopMcpServersConfig = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      description = "Generated MCP servers config for Claude Desktop (all servers)";
    };
    codeMcpServersConfig = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      description = "Generated MCP servers config for Claude Code (dev-focused servers)";
    };
    codexMcpServers = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      readOnly = true;
      description = "Generated MCP server definitions for Codex config.toml (dev-focused servers)";
    };
  };

  config = {
    custom = {
      inherit desktopMcpServersConfig codeMcpServersConfig codexMcpServers;
    };

    systemd.user.services = lib.mkIf sharedMcp {
      mcp-nixos = {
        Unit.Description = "mcp-nixos shared HTTP server";
        Service = {
          ExecStart = lib.getExe mcp-nixos-package;
          Environment = [
            "MCP_NIXOS_TRANSPORT=http"
            "MCP_NIXOS_HOST=127.0.0.1"
            "MCP_NIXOS_PORT=${toString sharedMcpPorts.nixos}"
            # No session state, so clients survive a daemon restart.
            "MCP_NIXOS_STATELESS_HTTP=1"
          ];
          Restart = "on-failure";
          RestartSec = 5;
          MemoryMax = "512M";
        };
        Install.WantedBy = ["default.target"];
      };
      # Binds every interface (no host option); the NixOS firewall only admits 22.
      mcp-context7 = {
        Unit.Description = "context7 MCP shared HTTP server";
        Service = {
          ExecStart = "${lib.getExe context7-mcp-package} --transport http --port ${toString sharedMcpPorts.context7}";
          # Default "required" rejects keyless requests; observe lets a client
          # without a key fall back to anonymous access, like stdio does.
          Environment = ["MCP_AUTH_ENFORCEMENT=observe"];
          Restart = "on-failure";
          RestartSec = 5;
          MemoryMax = "512M";
        };
        Install.WantedBy = ["default.target"];
      };
    };
  };
}
