{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  cfg = config.custom;
  yaziBookmarkKeymap =
    lib.concatMapStrings (b: ''

      [[mgr.prepend_keymap]]
      on = ["b", "${b.key}"]
      run = "cd ${b.path}"
      desc = "${b.desc}"
    '')
    cfg.yaziBookmarks;
in {
  # Off on every host: the terminal is Ghostty + tmux, and the zsh hooks start
  # several processes per prompt. Everything wezterm below follows this.
  programs.wezterm = {
    enable = false;
    enableZshIntegration = true;
    extraConfig = builtins.replaceStrings ["@configPath@" "@agentDeckPath@"] [cfg.configPath "${inputs.wezterm-agent-deck}/plugin/init.lua"] (builtins.readFile ../../config/wezterm/init.lua);
  };

  # GUI-launched WezTerm spawns the first shell with a minimal launchd env (no
  # TERMINFO_DIRS), so zsh's zle can't find the `wezterm` terminfo at startup —
  # hence "can't find terminal definition for wezterm" and a broken keymap until
  # a second shell inherits TERMINFO_DIRS. ~/.terminfo is the one dir ncurses
  # always searches without any env var, so mirror the entry there.
  home.file.".terminfo" = lib.mkIf config.programs.wezterm.enable {
    source = "${pkgs.wezterm.terminfo}/share/terminfo";
    recursive = true;
  };

  xdg.configFile = {
    "yazi/yazi.toml".source = ../../config/yazi/yazi.toml;
    "yazi/init.lua".source = ../../config/yazi/init.lua;
    "yazi/keymap.toml".text = (builtins.readFile ../../config/yazi/keymap.toml) + yaziBookmarkKeymap;
    "yazi/plugins/yamb.yazi" = {
      source = inputs.yamb-yazi;
      recursive = true;
    };
    "yazi/plugins/yafg.yazi" = {
      source = inputs.yafg-yazi;
      recursive = true;
    };
    "yazi/plugins/augment-command.yazi" = {
      source = inputs.augment-command-yazi;
      recursive = true;
    };
    "wezterm/colors/earthtone-light.toml" = lib.mkIf config.programs.wezterm.enable {source = "${inputs.earthtone-nvim}/extras/wezterm_light.toml";};
    "wezterm/colors/earthtone-dark.toml" = lib.mkIf config.programs.wezterm.enable {source = "${inputs.earthtone-nvim}/extras/wezterm_dark.toml";};
  };
}
