_: prev: let
  inherit (prev) lib;
in
  {
    pythonPackagesExtensions =
      prev.pythonPackagesExtensions
      # Skip aioboto3 tests (moto mock server sends duplicate Server header, rejected by newer aiohttp)
      ++ [
        (_: python-prev: {
          aioboto3 = python-prev.aioboto3.overridePythonAttrs (_: {
            doCheck = false;
            doInstallCheck = false;
          });
        })
      ]
      # Skip sandbox-flaky fastmcp tests:
      #  - rate-limiting recovery-over-time depends on wall-clock pacing
      #  - supabase integration test hits the network and times out (>5s) sandboxed
      ++ [
        (_: python-prev: {
          fastmcp = python-prev.fastmcp.overridePythonAttrs (old: {
            disabledTests =
              (old.disabledTests or [])
              ++ [
                "test_rate_limiting_recovery_over_time"
                "test_rate_limiting_with_different_operations"
                "test_unauthorized_access"
              ];
          });
        })
      ]
      # Skip jeepney checks (dbus + trio/outcome unavailable on macOS)
      ++ lib.optionals prev.stdenv.hostPlatform.isDarwin [
        (_: python-prev: {
          jeepney = python-prev.jeepney.overrideAttrs (_: {
            doInstallCheck = false;
            pythonImportsCheck = [];
          });
        })
      ]
      # lupa 2.7 bundles x86_64 libluajit.a — linker fails on aarch64-linux
      ++ lib.optionals (prev.stdenv.hostPlatform.isLinux && prev.stdenv.hostPlatform.isAarch64) [
        (_: python-prev: {
          lupa = python-prev.lupa.overridePythonAttrs (old: {
            disabledTests = (old.disabledTests or []) ++ ["luajit"];
            env = (old.env or {}) // {LUPA_NO_LUAJIT = "true";};
          });
        })
      ];

    # Drop timing-sensitive atuin pty e2e suites (cargo auto-discovers test
    # targets from tests/, so removing the file removes the target):
    #  - e2e_pty_proxy_stdin times out waiting for the proxy to exit on EOF
    #    in containers (e.g. docker aarch64-linux builds)
    #  - e2e_ai_sessions (darwin) fails a different test each run
    # On darwin also skip the output-capture test and every bash-preexec shell
    # variant, which time out in the sandbox (zsh/plain-bash variants pass).
    # The daemon's clip-vs-redact-timeout test races a wall-clock deadline
    # and loses under build load on any platform.
    atuin = prev.atuin.overrideAttrs (old: {
      preCheck =
        (old.preCheck or "")
        + ''
          rm crates/atuin/tests/e2e_pty_proxy_stdin.rs
        ''
        + lib.optionalString prev.stdenv.hostPlatform.isDarwin ''
          rm crates/atuin/tests/e2e_ai_sessions.rs
        '';
      checkFlags =
        (old.checkFlags or [])
        ++ ["--skip=a_long_output_is_clipped_not_dropped_for_taking_long_to_redact"]
        ++ lib.optionals prev.stdenv.hostPlatform.isDarwin [
          "--skip=filtered_commands_leave_no_captured_output"
          "--skip=bash_preexec"
        ];
    });

    # Skip flaky mcp-nixos test (test_read_text_file matches "Error" in store file content)
    mcp-nixos = prev.mcp-nixos.overrideAttrs (_: {
      doInstallCheck = false;
    });

    # Skip statix's insta snapshot suite: under the Nix sandbox the temp-file
    # path redaction leaves every snapshot empty ("---"), so all snapshot tests
    # spuriously fail. Upstream CI covers them; disable checks in our build.
    statix = prev.statix.overrideAttrs (_: {
      doCheck = false;
    });

    # better-sqlite3 11.10 calls v8::Object::GetPrototype, removed in Node 26's V8.
    # Drop once promptfoo ships a better-sqlite3 that builds on the default Node.
    promptfoo = prev.promptfoo.override {
      buildNpmPackage = prev.buildNpmPackage.override {nodejs = prev.nodejs_24;};
    };

    # nixd 2.9.4 doesn't compile against LLVM 23 (ParseCommandLineOptions gained
    # a VFS parameter). Drop once the lock includes NixOS/nixpkgs#606829.
    nixd = prev.nixd.override {llvmPackages = prev.llvmPackages_21;};

    # Disable ffmpeg due to CVEs (video previews disabled in yazi.toml anyway)
    yazi = prev.yazi.override {
      optionalDeps = with prev; [
        jq
        poppler-utils
        _7zz
        fd
        ripgrep
        fzf
        zoxide
        chafa
        resvg
      ];
    };
  }
  # deno: drop stale patch (fd331552) that's already applied upstream — breaks aarch64-linux build
  // lib.optionalAttrs (prev.stdenv.hostPlatform.isLinux && prev.stdenv.hostPlatform.isAarch64) {
    deno = prev.deno.overrideAttrs (old: {
      patches = lib.filter (p: !(lib.hasSuffix "fd331552de39501d47c43dc4b0c637b969402ab1.patch" (toString p))) (old.patches or []);
    });
  }
  // lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
    # Skip ast-grep check (test_scan_invalid_rule_id fails with illegal byte sequence in sandbox)
    ast-grep = prev.ast-grep.overrideAttrs (_: {
      doCheck = false;
    });

    # Skip curl-impersonate check (AppleIDN not compiled on macOS 15)
    curl-impersonate = prev.curl-impersonate.overrideAttrs (_: {
      doCheck = false;
    });

    # Fix direnv build: -linkmode=external requires cgo but it's disabled upstream; tests hang in sandbox
    direnv = prev.direnv.overrideAttrs (old: {
      doCheck = false;
      env = (old.env or {}) // {CGO_ENABLED = "1";};
    });

    # Skip duckdb tests (Trace/BPT trap crash on CI macOS runners)
    duckdb = prev.duckdb.overrideAttrs (_: {
      doInstallCheck = false;
    });
  }
