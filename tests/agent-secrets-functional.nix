# ─────────────────────────────────────────────────────────────────────────
# tests/agent-secrets-functional.nix
#
# Executes the rendered materializeAgentSecrets activation with real age and
# SSH keys, all made during the build. The module-eval suite covers option
# shapes; THIS suite covers decryption, replacement and what is left behind:
#
#   - SSH key only (option empty), with orphan removal and rotation
#   - native identities: missing, malformed, next to the SSH key, alone
#   - a run that fails before, during or after decryption: which files,
#     modes and messages remain
#   - a run that is terminated or killed while it holds plaintext
#   - umask and EXIT trap of the later activation steps, shell options of the
#     earlier ones
#   - names that differ only in case, on a volume of either kind
#   - no key material, recipient or secret value in any output
#
# Every case starts from its own directory and all failures are reported, so
# the suite can also be pointed at another version of the module (`module`).
#
# SPDX-License-Identifier: AGPL-3.0-only
# ─────────────────────────────────────────────────────────────────────────
{
  pkgs,
  module ? ../modules/home-manager/agent-secrets.nix,
}:

let
  inherit (pkgs) lib;

  # age-keygen 1.3.1 quotes an identity line it does not know in its error,
  # 1.3.2 does not. The module must keep such output out of the log in any
  # case, so this one always prints the file it rejects.
  talkativeKeygen = pkgs.writeShellScriptBin "age-keygen" ''
    ${pkgs.age}/bin/age-keygen "$@" || { cat "''${!#}" >&2; exit 1; }
  '';

  harness = import ./module-eval/harness.nix {
    inherit lib;
    pkgs = pkgs // {
      age = pkgs.symlinkJoin {
        name = "age-${lib.getVersion pkgs.age}";
        paths = [
          talkativeKeygen
          pkgs.age
        ];
      };
    };
  };

  # Discovery needs the .age names at evaluation time, real ciphertext exists
  # only during the build. So each source path of the rendered script is
  # pointed at sealed/, and evaluation fails when one is not found there.
  fixture = ./module-eval/fixtures/with-secrets;
  sources = [
    { store = "${fixture + "/shared"}/COLLIDE.age"; sealed = "sealed/shared/COLLIDE.age"; }
    { store = "${fixture + "/shared"}/SHARED_ONLY.age"; sealed = "sealed/shared/SHARED_ONLY.age"; }
    { store = "${fixture + "/host/test-host"}/COLLIDE.age"; sealed = "sealed/host/COLLIDE.age"; }
    { store = "${fixture + "/host/test-host"}/HOST_ONLY.age"; sealed = "sealed/host/HOST_ONLY.age"; }
  ];

  render =
    options:
    let
      result = harness.evalModule {
        inherit module;
        config.inspr.secrets.agents = {
          enable = true;
          encryptedRoot = fixture;
          hostname = "test-host";
          decryptedDir = "out/agents";
          retiredDirs = [ "retired" ];
        }
        // options;
      };
      script = result.config.home.activation.materializeAgentSecrets.data;
      pointed = lib.replaceStrings (map (s: s.store) sources) (map (s: s.sealed) sources) script;
      absent = lib.filter (source: !lib.hasInfix source.sealed pointed) sources;
    in
    if !result.success || result.failedAssertions != [ ] then
      throw "agent-secrets functional fixture failed module evaluation"
    else if absent != [ ] then
      throw "agent-secrets functional: not in the rendered script: ${lib.concatMapStringsSep ", " (s: s.sealed) absent}"
    else
      pkgs.writeText "agent-secrets-activation.sh" pointed;
in
pkgs.runCommand "agent-secrets-functional-tests"
  {
    nativeBuildInputs = [
      pkgs.age
      pkgs.bash
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.openssh
    ];
    default = render { };
    # A directory, an empty string, an absent file and a path with an unset
    # variable are all "not a file", even if the path without it would be one.
    native = render {
      identityFiles = [
        "$HOME/.ssh/$UNSET_VARIABLE/decoy"
        "$HOME/.ssh/id_ed25519"
      ];
      nativeIdentityFiles = [
        "$HOME/native.txt"
        "$HOME/second.txt"
        "$HOME/$UNSET_VARIABLE/decoy.txt"
        "$HOME"
        ""
      ];
    };
    # The tools Home Manager offers to activation steps; no /usr/bin.
    activationPath = lib.makeBinPath [
      pkgs.bash
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gnused
    ];
  }
  ''
    set -euo pipefail
    ${builtins.readFile ./agent-secrets-functional.sh}
    touch "$out"
  ''
