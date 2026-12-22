# Changelog

All notable changes to **inspr-modules** are documented here. The repository is
licensed AGPL-3.0-only (see [LICENSE](LICENSE)).

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
with [Semantic Versioning](https://semver.org/spec/v2.0.0.html) through 0.17.0
and [INSPR Calendar Versioning](docs/AGENTS-VERSIONING.md) after it: first as
`inspr-calendar-v2` (`INSPR-CalVer2`), then `inspr-calver-3` (`INSPR-CalVer3`)
with the identical coordinate. Earlier releases retain their original versions
in the private archive.

---

## [Unreleased]

---

## [261222033439.0.0] - 2026-12-22

### Added

- **`agent-secrets` accepts native age identities (INSPR-598).** The new option
  `inspr.secrets.agents.nativeIdentityFiles` lists identity files from
  `age-keygen`, for example post-quantum ones (`-pq`, age 1.3 or later). They are
  used in addition to the SSH key, so secrets sealed to either can be mixed while
  a host moves from one to the other. A file that cannot be used is skipped with a
  warning, and so is an unusable SSH key next to a usable native identity. The
  default is empty and adds nothing to the activation.
- The `agent-secrets-functional` check runs the rendered activation with real keys.

### Fixed

- **`agent-secrets` replaces files only after all of them could be decrypted
  (INSPR-598).** Before, each previous file was deleted ahead of its own
  decryption, so one unusable secret cost the working copy. A failed run now also
  names the secret. The `agent-secrets:` messages that existed before are unchanged.
  Overlapping activations no longer write into each other's files.
- Two secrets whose names differ only in case stop the activation where file names
  ignore case. Before, one of them was lost without a message.
- The step no longer passes its `umask 0277`, its EXIT trap and its variables on to
  later activation steps, and no longer replaces Home Manager's own EXIT trap.
- A retired directory that cannot be read gives a warning. Before, it stopped the
  activation without any message.
- On macOS a file with the immutable flag no longer stops the activation:
  `chflags` was not found in Home Manager's activation `PATH`.

---

## [261009132555.0.0] - 2026-10-09

### Changed

- **Fresh public history (INSPR-299).** The repository was re-created with a clean
  history; releases up to `261008075622.0.0` and their tags are archived privately.
  Consumers re-pin to the first release of this history. Module options, packages
  and existing checks are unchanged by this reset. The reset also removed
  operator-specific provenance and examples from the documentation, module
  comments and test fixtures, and made the leak guard generic: operator
  patterns now come from a private source, trusted CI runs require it, and a
  new check covers the pattern sources.
