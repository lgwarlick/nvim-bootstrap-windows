# Architectural Decisions

Accepted decisions must be followed (see AGENTS.md). Proposed decisions are not yet binding; they must be confirmed
(usually by the release compatibility check) and then marked Accepted or replaced.

Decisions are never deleted. A changed decision is marked **Superseded** and links to its replacement.

**Statuses:** Proposed · Accepted · Superseded

| ID | Decision | Status |
|---|---|---|
| [ADR-001](#adr-001-each-release-is-a-frozen-collection) | Each release is a frozen collection | Accepted |
| [ADR-002](#adr-002-release-versioning) | Release versioning | Accepted |
| [ADR-003](#adr-003-neovim-011-minimum) | Neovim 0.11 minimum | Superseded by ADR-004 |
| [ADR-004](#adr-004-neovim-012x-with-nvim-treesitter-main) | Neovim 0.12.x with nvim-treesitter `main` | Accepted |
| [ADR-005](#adr-005-per-user-install-without-admin-rights) | Per-user install without admin rights | Superseded by ADR-006 |
| [ADR-006](#adr-006-require-an-elevated-session) | Require an elevated session | Accepted |
| [ADR-007](#adr-007-two-tier-dependency-management) | Two-tier dependency management | Accepted |
| [ADR-008](#adr-008-plugin-pinning-and-restore-only-installs) | Plugin pinning and restore-only installs | Accepted |
| [ADR-009](#adr-009-pin-mason-registry-and-tools) | Pin Mason registry and tools | Accepted |
| [ADR-010](#adr-010-language-toolchain) | Language toolchain | Accepted |
| [ADR-011](#adr-011-rollback-scope) | Rollback scope | Superseded by ADR-020 |
| [ADR-012](#adr-012-x64-only-for-the-first-release) | x64 only for the first release | Accepted |
| [ADR-013](#adr-013-pester-version) | Pester version | Accepted |
| [ADR-014](#adr-014-c-compiler-zig) | C compiler: Zig | Accepted |
| [ADR-015](#adr-015-archive-tools-for-mason) | Archive tools for Mason | Accepted |
| [ADR-016](#adr-016-backup-location) | Backup location | Accepted |
| [ADR-017](#adr-017-powershell-7-for-the-powershell-language-server) | PowerShell 7 for the PowerShell language server | Superseded by ADR-029 |
| [ADR-018](#adr-018-pins-are-data-files-validated-against-documents) | Pins are data files, validated against documents | Accepted |
| [ADR-019](#adr-019-neovim-configuration-split-into-lua-modules) | Neovim configuration split into Lua modules | Accepted |
| [ADR-020](#adr-020-rollback-scope-and-method) | Rollback scope and method | Superseded by ADR-028 |
| [ADR-021](#adr-021-windows-sandbox-for-end-to-end-tests) | Windows Sandbox for end-to-end tests | Accepted |
| [ADR-022](#adr-022-releases-are-github-releases-from-tags-on-main) | Releases are GitHub Releases from tags on main | Accepted |
| [ADR-023](#adr-023-neovim-paths-without-an-installed-neovim) | Neovim paths without an installed Neovim | Accepted |
| [ADR-024](#adr-024-all-checks-and-approvals-before-any-install) | All checks and approvals before any install | Superseded by ADR-025 |
| [ADR-025](#adr-025-all-checks-before-any-install-wait-for-neovim-to-close) | All checks before any install; wait for Neovim to close | Accepted |
| [ADR-026](#adr-026-github-actions-checks-pull-requests) | GitHub Actions checks pull requests | Accepted |
| [ADR-027](#adr-027-psscriptanalyzer-for-powershell-static-analysis) | PSScriptAnalyzer for PowerShell static analysis | Accepted |
| [ADR-028](#adr-028-rollback-scope-and-method-revised) | Rollback scope and method (revised) | Accepted |
| [ADR-029](#adr-029-windows-powershell-51-for-the-powershell-language-server) | Windows PowerShell 5.1 for the PowerShell language server | Accepted |
| [ADR-030](#adr-030-smart-app-control-can-block-a-parser) | Smart App Control can block a parser | Accepted |
| [ADR-031](#adr-031-install-programs-for-the-whole-machine) | Install programs for the whole machine | Accepted |
| [ADR-032](#adr-032-recover-from-an-interrupted-run-automatically) | Recover from an interrupted run automatically | Accepted |
| [ADR-033](#adr-033-back-up-the-parser-revision-files) | Back up the parser revision files | Accepted |
| [ADR-034](#adr-034-what-a-failed-run-leaves-in-place) | What a failed run leaves in place | Accepted |
| [ADR-035](#adr-035-the-windows-build-of-end-to-end-results) | The Windows build of end-to-end results | Accepted |
| [ADR-036](#adr-036-an-approved-downgrade-uninstalls-the-newer-neovim) | An approved downgrade uninstalls the newer Neovim | Accepted |

---

## ADR-001: Each release is a frozen collection

- **Status:** Accepted (2026-11-23)
- **Context:** Plugins, Mason tools, and Neovim release independently. Installing "latest" produces combinations
  nobody has tested and makes installs non-reproducible.
- **Decision:** Every project release ships one fixed collection: an exact Neovim version, exact plugin commits,
  and exact Mason tool versions. A collection is "known good" only after passing the release compatibility check.
  Newer versions arrive only by cutting a new project release, never by updating in place.
- **Consequences:** Installs are reproducible (FR-01). Users wanting newer plugins wait for a release. Each release
  needs a compatibility check.

## ADR-002: Release versioning

- **Status:** Accepted (2026-11-23)
- **Context:** Release numbers should tell users how big a change is, and the riskiest change is a new Neovim
  baseline.
- **Decision:** Semantic versioning, defined for this project as:
  - **MAJOR** — Neovim minor version changes (e.g. 0.12 → 0.13).
  - **MINOR** — Neovim patch update (e.g. 0.12.6 → 0.12.7), compatible plugin or tool updates, or an added plugin.
  - **PATCH** — Bootstrapper fixes only; no pinned version changes.
- **Consequences:** Pin changes are never shipped as a PATCH. Changelog entries must state which pins changed.

## ADR-003: Neovim 0.11 minimum

- **Status:** Superseded by [ADR-004](#adr-004-neovim-012x-with-nvim-treesitter-main) (2026-11-23)
- **Context:** Current nvim-lspconfig and mason-lspconfig.nvim require Neovim's built-in `vim.lsp.config`
  (0.11+).
- **Decision:** Support Neovim 0.11 and later.
- **Why superseded:** nvim-treesitter has no version supporting both 0.11 and 0.12. Its `master` branch is frozen
  and supports only 0.10–0.11; its `main` branch requires 0.12+.

## ADR-004: Neovim 0.12.x with nvim-treesitter `main`

- **Status:** Accepted (2026-11-23)
- **Context:** See ADR-003. The current WinGet Neovim release is 0.12.6.
- **Decision:** Target Neovim 0.12.x and the actively developed nvim-treesitter `main` branch. The exact Neovim
  version per release is in COMPATIBILITY.md.
- **Consequences:** Adds tree-sitter-cli (≥ 0.26.1) and a C compiler as dependencies (ADR-007, ADR-014). Neovim
  0.11 is not supported.

## ADR-005: Per-user install without admin rights

- **Status:** Superseded by [ADR-006](#adr-006-require-an-elevated-session) (2026-11-23)
- **Decision:** Install Neovim per-user; require no administrator rights.
- **Why superseded:** The WinGet `Neovim.Neovim` package provides only a machine-scope MSI (installs to
  `%ProgramFiles%\Neovim`, depends on the machine-scope VC++ runtime). Installing Neovim via WinGet, an original
  requirement, therefore needs administrator rights.

## ADR-006: Require an elevated session

- **Status:** Accepted (2026-11-23)
- **Context:** See ADR-005. Several shared dependencies (e.g. Node.js LTS, 7-Zip) are also machine-scope
  installers.
- **Decision:** The bootstrapper runs in an elevated PowerShell session started by the account that will use Neovim,
  and checks for elevation at startup (NFR-02).
- **Consequences:**
  - If an administrator elevates with a *different* account, user paths would resolve to that account's profile.
    Running as the target user is therefore a documented precondition.
  - Configuration and plugin files are created by an elevated process. They inherit the profile's permissions, so
    unelevated Neovim should be able to read and update them; integration tests must confirm this.

## ADR-007: Two-tier dependency management

- **Status:** Accepted (2026-11-23)
- **Context:** Pinning everything exactly would mean upgrading or downgrading software the user already has,
  which breaks the safety rules "never modify unrelated applications" and "never upgrade dependencies outside
  approved scope."
- **Decision:**
  - **Tier A — release-owned, exact version:** Neovim, tree-sitter-cli, Mason registry and Mason tools.
  - **Tier B — shared, tested minimum:** Git, Node.js, Python, PowerShell 7 (ADR-017; removed by
    ADR-029), Terraform CLI, 7-Zip (removed by ADR-015), C compiler. If missing,
    install the release's tested version via WinGet. If present at or above the minimum, leave unchanged. If below
    the minimum, stop (FR-22).
- **Consequences:** Fresh installs are reproducible; existing machines may run newer Tier B versions than were
  tested. Versions and WinGet IDs are in COMPATIBILITY.md.

## ADR-008: Plugin pinning and restore-only installs

- **Status:** Accepted (2026-11-23)
- **Decision:**
  - Every plugin is pinned to an exact commit, selected using the policy in PLUGINS.md.
  - `src/config/lazy-lock.json` is the file lazy.nvim enforces; PLUGINS.md records the same commits for review,
    and a validation check confirms they match.
  - The bootstrapper runs `Lazy! restore` only — never `update` or `sync` — and disables lazy.nvim's update
    checker. lazy.nvim's own initial clone checks out its locked commit. In bootstrapper runs, lazy.nvim's startup
    step installs missing plugins at their locked commits, because `restore` skips them.
  - Optional plugin dependencies are excluded unless approved (`nvim-web-devicons` and `friendly-snippets` are not
    approved).
- **Consequences:** Plugin commits are listed in two files; the validation check keeps them from drifting.

## ADR-009: Pin Mason registry and tools

- **Status:** Accepted (2026-11-23)
- **Context:** Mason installs the newest tool versions by default, and its package registry changes daily.
- **Decision:** Pin the Mason registry to a release tag and install each Mason tool as `name@version`. Pins are in
  PLUGINS.md.
- **Consequences:** Tool versions only change with a project release.

## ADR-010: Language toolchain

- **Status:** Accepted (2026-11-23)
- **Decision:**

  | Language | Language server | Formatter | Linter |
  |---|---|---|---|
  | PowerShell | powershell_es | PowerShell Editor Services (built in) | PSScriptAnalyzer (via powershell_es) |
  | Terraform | terraformls | `terraform fmt` (Terraform CLI) | tflint |
  | YAML | yamlls | prettier | yamllint |

- **Consequences:** yamlls and prettier require Node.js; yamllint requires Python; `terraform fmt` requires the
  Terraform CLI. All are Tier B dependencies.

## ADR-011: Rollback scope

- **Status:** Superseded by [ADR-020](#adr-020-rollback-scope-and-method) (2026-11-25)
- **Decision:** On failure, restore the Neovim configuration and plugin data from backup. If the run changed the
  Neovim version, reinstall the previous version via WinGet. Never uninstall Neovim or Tier B dependencies. Never
  delete backups automatically. Details are in ROLLBACK.md.
- **Consequences:** The bootstrapper must record the Neovim version it found before changing it. Restoring an older
  Neovim requires that version to still be available from WinGet.

## ADR-012: x64 only for the first release

- **Status:** Accepted (2026-11-23)
- **Context:** The development machine is the test device for the first release, and it is x64.
- **Decision:** Support x64 only (NFR-08). Other architectures (e.g. ARM64) may be added in later releases; the
  plugins and WinGet packages in use also publish ARM64 builds.
- **Consequences:** Adding an architecture requires running the release compatibility check on it.

## ADR-013: Pester version

- **Status:** Accepted (2026-11-25)
- **Context:** The only Pester on the host is the Windows built-in 3.4.0, which uses legacy syntax. Pester 5.9.1
  (2026-08-11) is the newest 5.x release. Pester 6.2.0 (2026-09-09) also supports Windows PowerShell 5.1 but was
  not chosen: Pester 5 syntax is mature and widely documented.
- **Decision:** Pester 5.9.1 exactly, installed side by side in CurrentUser scope as a development prerequisite
  (NFR-07). The built-in 3.4.0 is left untouched, and test runners import the pinned version explicitly.
- **Consequences:** Moving to Pester 6 is a future decision and would require migrating the test suite.

## ADR-014: C compiler: Zig

- **Status:** Accepted (2026-12-27). Confirmed by the release compatibility check in issue #109.
- **Context:** nvim-treesitter `main` builds parsers with tree-sitter-cli, which needs a C compiler. LLVM's WinGet
  package is a machine-scope installer; Zig (`zig.zig`) is a portable single binary.
- **Decision:** Use Zig as the C compiler (Tier B).
- **Evidence:** All four pinned parsers build with Zig 0.17.1 and highlight. The check also confirms that Zig built them
  and not MSVC, which the reference test device has.
- **Consequences:** tree-sitter-cli does not find Zig by itself, so the bootstrapper names a wrapper script for it
  (COMPATIBILITY.md, known issue 6). The fallback, LLVM (`LLVM.LLVM`), is not needed.

## ADR-015: Archive tools for Mason

- **Status:** Accepted (2026-12-27). Confirmed in issue #109.
- **Context:** On Windows, mason.nvim documents needing GNU tar plus an archiver such as 7-Zip. Windows 11's built-in
  `tar.exe` is bsdtar, not GNU tar.
- **Decision:** Use Windows' built-in `tar.exe`. Neither GNU tar nor 7-Zip is a dependency. The proposal included 7-Zip;
  the owner removed it on 2026-12-27 (#147).
- **Evidence:** Every program that Neovim started during a full install of the pinned tools and parsers was recorded.
  Mason installs every pinned tool without running `tar` or 7-Zip: its zip files are unpacked by Windows PowerShell. The
  command that Mason uses for `.tar.gz` files also works with bsdtar 3.8.9. nvim-treesitter unpacks all four parsers with
  bsdtar. The release compatibility check passes when Mason cannot find 7-Zip.
- **Consequences:** Changes the dependency list in ADR-007. 7-Zip is not in the requirements, the release manifest, or
  the code, and a test fails if it is added to the manifest again. A later release that pins a tool in another archive format, such as `.tar.xz`, must check this
  again. A 7-Zip that is already on a user's machine is left alone.

## ADR-016: Backup location

- **Status:** Accepted (2026-11-25)
- **Context:** Backups must survive a failed run and must never be deleted automatically (FR-62).
- **Decision:** Store backups under `%LOCALAPPDATA%\nvim-bootstrap\backups\<timestamp>\`, outside the folders
  being replaced. Keep all backups; the user removes old ones manually. Backup contents and manifest format are
  defined in ROLLBACK.md.
- **Consequences:** Backups accumulate over time. A user-initiated cleanup command could be added in a later release.

## ADR-017: PowerShell 7 for the PowerShell language server

- **Status:** Superseded by [ADR-029](#adr-029-windows-powershell-51-for-the-powershell-language-server) (2026-12-25).
- **Context:** nvim-lspconfig starts PowerShell Editor Services with `pwsh` (PowerShell 7) by default. PowerShell
  Editor Services v4.7.0 targets supported PowerShell 7 releases and supports Windows PowerShell 5.1 only on a
  best-effort basis; running it under 5.1 also needs an execution policy override. The reference test device has
  no PowerShell 7, so PowerShell language support would fail out of the box.
- **Decision:** Add PowerShell 7 (`Microsoft.PowerShell`) as a Tier B dependency and run the PowerShell language
  server on it. The bootstrapper itself still runs on Windows PowerShell 5.1.
- **Consequences:** One more shared dependency, installed machine-wide when missing. Version minimum is in
  COMPATIBILITY.md.

## ADR-018: Pins are data files, validated against documents

- **Status:** Accepted (2026-11-25)
- **Context:** Versions must be readable by code and reviewable by people, without the two drifting apart.
- **Decision:** Code reads pins only from data files: `src/ReleaseManifest.psd1` (Neovim, tree-sitter-cli, Tier B),
  `src/config/lazy-lock.json` (plugins), and `src/config/lua/config/pins.lua` (Mason registry, Mason tools, parsers).
  COMPATIBILITY.md and PLUGINS.md record the same values for review. `scripts/Invoke-Validation.ps1` fails if any
  data file and its document disagree.
- **Consequences:** Every pin change edits a data file and its document together. Pins are never hardcoded in
  functions.

## ADR-019: Neovim configuration split into Lua modules

- **Status:** Accepted (2026-11-25)
- **Context:** The original intended layout had a single `init.lua`.
- **Decision:** Split the configuration into `init.lua`, `lua/config/*.lua`, and one `lua/plugins/*.lua` file per
  plugin area. File list in ARCHITECTURE.md.
- **Consequences:** Easier to read and to change one area per release. The deployed configuration is a directory
  tree; backup and deployment treat `src/config/` as one unit.

## ADR-020: Rollback scope and method

- **Status:** Superseded by [ADR-028](#adr-028-rollback-scope-and-method-revised) (2026-12-20). Accepted
  2026-11-25; superseded [ADR-011](#adr-011-rollback-scope).
- **Context:** ADR-011 named only configuration and `nvim-data\lazy`, but a run also replaces Mason tools and
  tree-sitter parsers; restoring plugins alone would leave a mismatched set. The Neovim WinGet package is an MSI,
  which may refuse to install an older version over a newer one.
- **Decision:**
  - Back up and restore, as one set: the configuration, `stdpath('data')\lazy`, `stdpath('data')\mason`, and
    `stdpath('data')\site\parser` and `site\queries`. Other user data (undo, swap, shada, logs) is never touched.
  - Back up by **moving** after approval, then verifying; restore by **copying** back so the backup stays intact.
    Files from a failed run are moved into the backup, never deleted. Stop if a live folder is on a different
    drive from the backup folder.
  - Reinstall the previous Neovim version on rollback. If it cannot be installed over the newer one, uninstall the
    newer Neovim immediately before reinstalling, but only after confirming WinGet still offers the previous
    version. Neovim is never uninstalled in any other situation, and shared dependencies are never uninstalled.
  - Never delete backups automatically.
- **Consequences:** Every non-trivial install starts from empty plugin and tool folders (clean, reproducible).
  Details in ROLLBACK.md.

## ADR-021: Windows Sandbox for end-to-end tests

- **Status:** Accepted (2026-11-25). Its last consequence, that the sandbox matches the Windows build of the reference
  test device, is superseded by [ADR-035](#adr-035-the-windows-build-of-end-to-end-results).
- **Context:** Some behavior can only be proven with real installs: a fresh-machine run, a real Neovim downgrade and
  rollback, and interrupted runs. AGENTS.md forbids destructive integration tests on the host. The reference test
  device (Windows 11 Pro, hypervisor running) supports Windows Sandbox, and is the test device for future releases.
- **Decision:** Run real end-to-end tests in Windows Sandbox, which starts from a clean Windows 11 each launch and is
  discarded on close. Enabling the Windows Sandbox optional feature on the reference test device is a one-time host
  change made by the project owner or with explicit approval.
- **Consequences:** Every release can be verified on a clean machine. Test setup must install WinGet inside the
  sandbox, since it is not preinstalled. The sandbox uses the host's Windows build, so it matches the reference test
  device.

## ADR-022: Releases are GitHub Releases from tags on main

- **Status:** Accepted (2026-11-25). Further release details are open in PHASE-07-release.md.
- **Context:** Releases must be easy to download and run, reproducible, and built the same way every time. Older
  releases are not supported, so there is no need to maintain several release lines.
- **Decision:**
  - A release is a GitHub Release in the public repository, built by an Azure DevOps pipeline owned by the project
    owner.
  - Each release is a tag on a commit on `main`; there are no release branches. Development branches are deleted
    after merging.
  - The pipeline runs on a merge to `main` whose commit or pull request title starts with a release prefix; the
    prefix sets how the version number is incremented, following ADR-002.
  - A validation check requires every place the version appears to match.
  - The release asset contains what is needed to run the bootstrapper, README.md, CHANGELOG.md, and a checksum file.
  - Only the latest release is supported; fixes ship in the next release.
- **Consequences:** Users always download from GitHub Releases. Prefix format, where the version is written, and
  how machine-only tests fit into the pipeline are open in PHASE-07-release.md.

## ADR-023: Neovim paths without an installed Neovim

- **Status:** Accepted (2026-11-25). Decided in issue #5.
- **Context:** Path resolution asked the installed Neovim for `stdpath('config')` and `stdpath('data')`. In a
  `-WhatIf` run on a machine without Neovim, step 2 only reports the install, so there is no Neovim to ask, yet
  FR-71 requires `-WhatIf` to report every change, and PHASE-06 requires a `-WhatIf` run of the fresh-machine
  scenario. Checks that move into step 0 (issue #6) also need the paths before Neovim is installed.
- **Decision:**
  - When Neovim is installed, its own `stdpath('config')` and `stdpath('data')` are used.
  - When it is not, the paths are computed the way Neovim computes them on Windows: `NVIM_APPNAME` (default
    `nvim`) under `XDG_CONFIG_HOME` for the configuration and with a `-data` suffix under `XDG_DATA_HOME` for data,
    falling back to `%LOCALAPPDATA%` when an `XDG_*` variable is not set. The exact rule is in ARCHITECTURE.md,
    Path resolution.
  - Unit tests mock both paths. A Compatibility-suite test confirms the computed paths match Neovim's own answer
    for the same environment.
- **Consequences:** `-WhatIf` reports concrete paths on a fresh machine, and precondition checks can run in step 0.
  If a future Neovim changes how it computes these paths, the Compatibility-suite test fails and the rule is
  updated with the Neovim pin. Rejected: reporting without paths (vague `-WhatIf` output), and always computing
  from the environment (drops Neovim as the source of truth when it is present).

## ADR-024: All checks and approvals before any install

- **Status:** Superseded by [ADR-025](#adr-025-all-checks-before-any-install-wait-for-neovim-to-close) (2026-11-27).
  Decided in issue #6.
- **Context:** Shared (Tier B) dependencies were installed in step 1, before later checks that stop the run: FR-13
  and the FR-12 downgrade approval (step 2), and FR-34, the configuration approval (FR-33), and the different-drive
  check (step 5). Exit code 3 ("stopped before changing anything") was then false, and exit 1 ("nothing changed, or
  everything rolled back") was false too, because Tier B installs are never uninstalled (ADR-020). Declining the
  configuration overwrite could leave newly installed programs behind.
- **Decision:**
  - Step 0 runs every check and approval that does not depend on an install: preflight, Tier B detection including
    the below-minimum stop (FR-22), FR-13, the FR-12 downgrade approval, FR-34 (Neovim running), the FR-33
    configuration approval, and the different-drive check. Paths come from ADR-023 when Neovim is not installed.
  - Exit 3 keeps its strict meaning: stopped before changing anything.
  - FR-34 is checked again immediately before anything is written to the configuration or data folders, because
    Neovim can be started while steps 1–3 run. A failure there exits 1.
  - Exit 1 is amended: shared dependencies installed earlier in the run are kept (ADR-020) and listed in the
    summary. NFR-09 is worded to match.
- **Consequences:** All prompts come at the start of a run, and unattended runs fail before installing anything.
  Rejected: redefining exit 3 to allow kept Tier B installs (loses the "nothing changed" guarantee); moving only
  the cheap checks (leaves the configuration approval after installs); requiring that Neovim is not installed
  (conflicts with FR-02, FR-11, NFR-06 idempotency, and repair mode, and does not protect the pin after install).
- **Why superseded:** Failing at the FR-34 recheck rolled back a run the user could fix by closing Neovim, and a
  Neovim opened later in the run could leave rollback unable to restore locked files (exit 2). ADR-025 keeps this
  decision and changes what happens when Neovim is found running after step 0.

## ADR-025: All checks before any install; wait for Neovim to close

- **Status:** Accepted (2026-11-27). Supersedes [ADR-024](#adr-024-all-checks-and-approvals-before-any-install).
  Decided in issue #29.
- **Context:** Under ADR-024 the FR-34 recheck before the first write failed the run with exit 1. A run can take
  several minutes, so the user can open Neovim after step 0. Failing at the recheck rolled back a changed Neovim
  while Neovim was running, and a Neovim opened after the recheck could make a later step fail and leave rollback
  unable to restore locked files (exit 2, manual recovery). FR-34 says the bootstrapper does nothing while Neovim
  is open.
- **Decision:**
  - Step 0 runs every check and approval that does not depend on an install: preflight, Tier B detection including
    the below-minimum stop (FR-22), FR-13, the FR-12 downgrade approval, FR-34 (Neovim running), the FR-33
    configuration approval, and the different-drive check. Paths come from ADR-023 when Neovim is not installed.
  - Exit 3 keeps its strict meaning: stopped before changing anything.
  - FR-34 is checked again immediately before anything is written to the configuration or data folders. If Neovim
    is running, an interactive run pauses, asks the user to close Neovim, checks again, and continues once it is
    closed. If the user cancels, the run fails with exit 1 and rolls back.
  - Before rollback moves, copies, or reinstalls anything, it checks FR-34 the same way and continues once Neovim
    is closed. If the user cancels, rollback changes nothing further and the run exits 2 with the backup and log
    paths printed.
  - Unattended runs (a non-interactive session, or `-Force`) never pause: the recheck fails with exit 1, and
    rollback stops before touching anything with exit 2, printing the backup and log paths.
  - Exit 1 is amended: shared dependencies installed earlier in the run are kept (ADR-020) and listed in the
    summary. NFR-09 is worded to match.
- **Consequences:** All approvals still come at the start of a run, and unattended runs still fail before
  installing anything. In an interactive run, opening Neovim mid-run costs a prompt instead of a rollback or a
  half-restored machine. Rejected: keeping ADR-024's failing recheck (see above); checking for Neovim before every
  step (the rollback check already covers Neovim being opened at any point); and the alternatives rejected in
  ADR-024.

## ADR-026: GitHub Actions checks pull requests

- **Status:** Accepted (2026-11-25). Decided in issue #16.
- **Context:** AGENTS.md allows pull requests to merge automatically once required checks pass, but no checks
  existed, so auto-merge verified nothing.
- **Decision:**
  - A GitHub Actions workflow on `windows-latest` runs `scripts/Invoke-Validation.ps1` and the Unit and Integration
    suites on every pull request, in Windows PowerShell 5.1. It installs Pester 5.9.1 (ADR-013) on the runner.
  - Documents checks are part of `Invoke-Validation.ps1`, so there is one entry point.
  - Actions are pinned by commit SHA.
  - The job is a required status check on `main`. The owner confirms the ruleset change before it is applied.
  - The Compatibility suite and Windows Sandbox end-to-end tests (ADR-021) stay manual release gates.
  - `azure-pipelines.yml` remains the release pipeline (ADR-022).
- **Consequences:** Auto-merge waits for the same checks that run locally. The runner is Windows Server, not
  Windows 11, so a passing check does not replace the release compatibility check on the reference test device.
  Rejected: a documents-only check, and no CI (merges always manual).

## ADR-027: PSScriptAnalyzer for PowerShell static analysis

- **Status:** Accepted (2026-11-25; details 2026-12-08). Decided in issue #17.
- **Context:** The only PowerShell check was the 5.1 parser, which finds syntax errors but not unsafe or
  non-idiomatic code. CodeQL does not analyze PowerShell. PSScriptAnalyzer is the standard PowerShell linter and runs
  on Windows PowerShell 5.1.
- **Decision:**
  - PSScriptAnalyzer **1.25.0** exactly (PSGallery, 2026-03-20), installed in CurrentUser scope as a development
    prerequisite, like Pester (ADR-013, NFR-07). The bootstrapper never installs or uses it.
  - `scripts/Invoke-Validation.ps1` runs it over every PowerShell file, so it gates every pull request through CI
    (ADR-026). The CI job installs the same version.
  - The default rule set applies. Files under `tests/` use `tests/PSScriptAnalyzerSettings.psd1`, which excludes
    only `PSUseDeclaredVarsMoreThanAssignments`: Pester shares `BeforeAll`/`BeforeEach` variables with `It` blocks,
    which the analyzer cannot see. Each exclusion there, and each per-function suppression elsewhere, states its
    reason.
  - In GitHub Actions, validation also writes each failure, from every check, as an error annotation on the file
    and line of the pull request (2026-12-08, #38). This replaces the SARIF upload to code scanning decided in #17:
    findings cannot reach `main`, so a code scanning alert list would stay nearly empty, and SARIF needed a
    converter, `security-events: write`, and a trigger on `main`.
- **Consequences:** A finding fails validation and therefore the required pull request check. Moving to a newer
  version is a decision of its own, because new rules can fail existing code. Rejected: relying on the parser check
  and code review alone; SARIF upload to code scanning (#38).

## ADR-028: Rollback scope and method (revised)

- **Status:** Accepted (2026-12-20). Supersedes [ADR-020](#adr-020-rollback-scope-and-method). Decided in
  issue #86. When Neovim may be uninstalled is superseded by
  [ADR-036](#adr-036-an-approved-downgrade-uninstalls-the-newer-neovim).
- **Context:** Under ADR-020 nothing is ever deleted. When a backup fails and every moved item is moved back and
  verified (ROLLBACK.md, "How backup works", step 5), the run's new backup folder is left holding only
  `manifest.json` (`status: created`) and empty folders. It is not a backup, yet the FR-63 check, which looks at the
  newest backup, would take it for a run that never finished.
- **Decision:** ADR-020 is kept in full, with one exception:
  - Back up and restore, as one set: the configuration, `stdpath('data')\lazy`, `stdpath('data')\mason`, and
    `stdpath('data')\site\parser` and `site\queries`. Other user data (undo, swap, shada, logs) is never touched.
  - Back up by **moving** after approval, then verifying; restore by **copying** back so the backup stays intact.
    Files from a failed run are moved into the backup, never deleted. Stop if a live folder is on a different
    drive from the backup folder.
  - Reinstall the previous Neovim version on rollback. If it cannot be installed over the newer one, uninstall the
    newer Neovim immediately before reinstalling, but only after confirming WinGet still offers the previous
    version. Neovim is never uninstalled in any other situation, and shared dependencies are never uninstalled.
  - Never delete backups automatically.
  - **Exception:** when a backup fails and every moved item was moved back and verified, the run removes the backup
    folder it created, but only if that folder holds nothing but `manifest.json` and empty folders. It removes them
    one by one, never recursively, in one function (`Remove-EmptyBackupFolder`), the only place in `src/` allowed to
    delete; the validation check enforces this. If moving back failed, or the folder holds anything else, the
    folder is kept.
- **Consequences:** As ADR-020, and a failed backup leaves no empty folder behind, so the newest backup folder is
  always a real backup. Rejected: a new manifest status such as "moved back" (the empty folder stays, and every
  reader of backups must skip it); removing the folder when moving back failed (it may hold the user's only copy).

## ADR-029: Windows PowerShell 5.1 for the PowerShell language server

- **Status:** Accepted (2026-12-25). Supersedes [ADR-017](#adr-017-powershell-7-for-the-powershell-language-server).
  Decided in issue #132.
- **Context:** WinGet installs PowerShell 7.7.0 only as an MSIX package, which provides `pwsh` as an App Execution
  Alias. Detection ignores aliases (COMPATIBILITY.md, known issue 2), so an install would end with "not found".
  Accepting the alias is not enough: nvim-lspconfig also refuses to start the server through it. Nothing else in the
  release uses PowerShell 7. On the reference test device, PowerShell Editor Services v4.7.0 starts, completes,
  lints, and formats on Windows PowerShell 5.1.
- **Decision:**
  - The PowerShell language server runs on Windows PowerShell 5.1, which is part of Windows 11. PowerShell 7 is no
    longer a dependency.
  - `lua/plugins/lsp.lua` starts the server with its own command, because nvim-lspconfig's cannot set the execution
    policy. `-ExecutionPolicy Bypass` applies to that process only; no setting on the machine changes.
- **Consequences:** One less program to install. Scripts are checked as 5.1, so syntax that only PowerShell 7 has is
  reported as an error, also in scripts written for PowerShell 7 (this answers #114). PowerShell Editor Services
  supports 5.1 only on a best-effort basis, so each release that changes its pin must prove it still works; a test
  does. An execution policy set by Group Policy takes precedence and can block the server. Rejected: accepting the
  `pwsh` alias (needs a custom command as well, and an exception in detection); pinning a 7.6 release that still has
  an MSI (newer versions do not); dropping PowerShell as a language.

## ADR-030: Smart App Control can block a parser

- **Status:** Accepted (2026-12-26). Decided in issue #135.
- **Context:** Smart App Control, a Windows 11 security feature, blocks unsigned programs and libraries that it does not
  trust. A tree-sitter parser built on the machine is always new and unsigned. On the reference test device, 5 of 16
  parser builds with Zig and 1 of 8 with MSVC were blocked, not always the same parser. Failing the run would roll back
  the whole configuration (FR-60) because one language lacks its highlighting.
- **Decision:**
  - A blocked parser is reported and does not fail the run (FR-50). The next run tries it again. A parser that is
    missing for any other reason still fails the run.
  - If Smart App Control is on and the run would build a parser, step 0 says so and lets the user continue, or stop and turn it off first (FR-51). The
    bootstrapper never changes the setting.
  - A later release is to provide signed, prebuilt parsers, so that nothing is built on the user's machine (#136).
- **Consequences:** With Smart App Control on, highlighting can be incomplete after a successful run. The release
  compatibility check runs with it off, because a blocked parser would hide a real failure. Rejected for 1.0.0:
  building a blocked parser again until one is allowed (works around a security feature); refusing to run while it is
  on; signed parsers (need a certificate and a build process).

## ADR-031: Install programs for the whole machine

- **Status:** Accepted (2026-12-27). Decided in issue #149.
- **Context:** Some WinGet packages can be installed for one user or for the whole machine. Without a choice, Terraform,
  Zig, and tree-sitter-cli were installed for one user on the reference test device. WinGet refuses to update or
  uninstall such a package from an elevated session, and the bootstrapper always runs elevated (ADR-006). A later
  release could then not replace tree-sitter-cli, which must have an exact version (FR-20). Seen with Terraform.
- **Decision:** Every WinGet install uses `--scope machine`. All six packages offer it at their pinned versions.
- **Consequences:**
  - The programs are available to every account on the machine. Terraform, Zig, and tree-sitter-cli are found through
    `%ProgramFiles%\WinGet\Links`, which WinGet adds to the machine PATH.
  - A program that the user already has is still left alone at an acceptable version (ADR-007), also if it was installed
    for one user. If such a tree-sitter-cli has another version, the pinned one is installed next to it. The session's
    PATH has the machine entries first, so the pinned one is found.
  - A release that adds a package must check that it offers a machine-wide install.

## ADR-032: Recover from an interrupted run automatically

- **Status:** Accepted (2026-11-25; recorded 2026-12-27). Decided in issue #13.
- **Context:** FR-63 first said to stop when the newest backup belongs to a run that never finished, and to explain how
  to restore it. Nothing recorded that the user had dealt with it, so every later run would have stopped again.
- **Decision:**
  - The next run recovers by itself. It reports the interrupted run, asks for approval as in FR-33, keeps the partial
    state in a new backup folder, restores the configuration, the plugin data, and the previous Neovim version with the
    same logic as rollback, marks the backup resolved, and continues with the normal run.
  - Without approval the run stops with exit code 3 and changes nothing. If the recovery fails, it exits 2.
  - If WinGet no longer offers the previous Neovim version, the recovery keeps the installed one, reports it, and
    continues (decided 2026-12-27). Automatic rollback is unchanged: there it still ends with exit code 2 (ADR-028).
  - There is no new parameter. Details are in ROLLBACK.md.
- **Consequences:** Users never restore by hand or edit a manifest after an interruption. A completed recovery is kept
  when a later step of the run fails, so exit code 1 allows for it (NFR-09). Rejected: stopping until the user runs
  `Restore-ConfigurationBackup`; an `-AcknowledgeInterruptedRun` switch; stopping when
  the previous Neovim version is no longer offered (every later run would stop too, although step 2 replaces that
  version anyway).

## ADR-033: Back up the parser revision files

- **Status:** Accepted (2026-12-28). Extends the backup scope of
  [ADR-028](#adr-028-rollback-scope-and-method-revised). Decided in issue #179.
- **Context:** nvim-treesitter records the revision of each parser it installs in
  `stdpath('data')\site\parser-info\<name>.revision`. ADR-028 does not list that folder, so a run overwrote existing
  files there without a backup, and a rollback left the failed run's files next to the restored parsers.
- **Decision:** `site\parser-info` is backed up and restored in the same set as `site\parser` and `site\queries`.
  Everything else in ADR-028 is unchanged.
- **Consequences:** After a rollback, the revision files again describe the restored parsers. A backup made before this
  decision does not list the folder; restoring it leaves the folder as it is. Rejected: documenting an exception to
  the rule that nothing is overwritten without a backup.

## ADR-034: What a failed run leaves in place

- **Status:** Accepted (2026-12-28). Adds to [ADR-028](#adr-028-rollback-scope-and-method-revised). Decided in issue
  #175.
- **Context:** Rollback restores from the backup and reinstalls the previous Neovim. No document covered two cases: a
  run that fails without having made a backup (a fresh machine, or a repair of the plugin data), and a tree-sitter-cli
  that the run installed.
- **Decision:** Both are left in place, reported in the summary and the log, and do not change the exit code (1 if
  everything else was rolled back).
  - Without a backup, the configuration and plugin data that the run had already installed stay. The next run
    continues from there.
  - tree-sitter-cli stays at the release's version, also if another version was installed before.
- **Consequences:** Nothing of the user's is replaced in the first case, and a rerun reuses finished downloads. In the
  second case, a user who had another tree-sitter-cli version keeps the release's version after a failed run; the
  bootstrapper uses the program only to build parsers. Rejected: moving the files into a new folder under `backups\` and
  reinstalling the previous tree-sitter-cli (more rollback steps that can fail themselves, for little gain).

## ADR-035: The Windows build of end-to-end results

- **Status:** Accepted (2026-12-28). Supersedes the last consequence of
  [ADR-021](#adr-021-windows-sandbox-for-end-to-end-tests). Decided in issue #185.
- **Context:** ADR-021 says that Windows Sandbox uses the host's Windows build and so matches the reference test device.
  The first real runs showed otherwise: the sandbox reports build 26100, and the device reports build 26300.
- **Decision:** An end-to-end result counts for the Windows build that the sandbox reports, which is recorded in the
  `result.json` of each run. The build of the reference test device is covered by the release compatibility check, which
  runs on the device itself. Everything else in ADR-021 is unchanged.
- **Consequences:** Evidence from end-to-end tests names its Windows build. Real installs, downgrades, and rollbacks are
  not tested on the device's own build when the two differ. Rejected: first investigating whether the sandbox can run
  the device's build.

## ADR-036: An approved downgrade uninstalls the newer Neovim

- **Status:** Accepted (2026-12-29). Supersedes the sentence in
  [ADR-028](#adr-028-rollback-scope-and-method-revised) that Neovim is never uninstalled outside a rollback. Decided in
  issue #197.
- **Context:** A user can approve installing the release's Neovim over a newer one (FR-12). The end-to-end test of #163
  showed that WinGet always refuses that (ROLLBACK.md, "Observed behavior: Neovim downgrade"), so an approved downgrade
  could only fail.
- **Decision:** Step 2 replaces a newer Neovim as a rollback does: if WinGet refuses to install the pinned version over
  it, uninstall the newer Neovim and immediately install the pinned one.
  - Only with the approval of FR-12, whose prompt says that the newer version is uninstalled, and only after confirming
    that WinGet still offers the pinned version.
  - Nothing is uninstalled when the install fails for another reason, or when the installed Neovim is older.
  - If the run fails afterwards, rollback installs the newer version again (FR-61).
  - One function uninstalls Neovim, for both cases. Shared dependencies are still never uninstalled.
- **Consequences:** An approved downgrade works. For a short time no Neovim is installed; if the run is stopped then, the
  next run installs the pinned version. Rejected: removing the approval, so that a newer Neovim always stops the run
  (changes FR-12, and the user would have to uninstall it by hand).
