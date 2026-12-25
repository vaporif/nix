# Integration test for XDG config path substitution.
# Verifies that @configPath@ placeholders are replaced in the yazi config at
# build time, and that disabled wezterm installs no config.
{
  pkgs,
  home-manager,
  inputs,
  ...
}:
import ./run-vm-test.nix pkgs {
  name = "xdg-config-paths";

  nodes.machine = {...}: {
    imports = [home-manager.nixosModules.home-manager];

    home-manager = {
      useGlobalPkgs = true;
      useUserPackages = true;
      extraSpecialArgs = {inherit inputs;};
      users.testuser = {...}: {
        imports = [
          ../modules/options.nix
          ../home/common/xdg.nix
        ];

        home.stateVersion = "24.11";

        custom = {
          user = "testuser";
          system = "aarch64-linux";
          configPath = "/home/testuser/.config/nix-darwin";
        };
      };
    };

    users.users.testuser = {
      isNormalUser = true;
      home = "/home/testuser";
    };
  };

  testScript = let
    weztermConf = "/home/testuser/.config/wezterm/wezterm.lua";
    yaziKeymap = "/home/testuser/.config/yazi/keymap.toml";
  in ''
    machine.wait_for_unit("multi-user.target")

    # Test 1: wezterm is disabled, so no config is installed
    machine.fail("test -e ${weztermConf}")

    # Test 2: yazi keymap exists
    machine.succeed("test -f ${yaziKeymap}")

    # Test 3: No unreplaced @configPath@ in yazi keymap
    machine.fail("grep -q '@configPath@' ${yaziKeymap}")

    # Test 4: Substituted configPath value is present in yazi keymap
    machine.succeed("grep -q '/home/testuser/.config/nix-darwin' ${yaziKeymap}")
  '';
}
