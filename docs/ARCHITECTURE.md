# Architecture

How the bootstrapper is built. What it must do is in [REQUIREMENTS.md](REQUIREMENTS.md); versions are in
[COMPATIBILITY.md](COMPATIBILITY.md) and [PLUGINS.md](PLUGINS.md); backup and restore details are in
[ROLLBACK.md](ROLLBACK.md); the reasons behind key choices are in [DECISIONS.md](DECISIONS.md).

## Design principles

1. **Thin entry point, small functions.** `bootstrap.ps1` only parses parameters, calls one orchestrator function,
   and converts the result to an exit code. All logic lives in small, individually testable module functions.
2. **Test, then set.** Every step first checks whether the machine is already in the desired state. If so, it
   reports "no change" and does nothing (FR-70). The one exception is a running Neovim: the run stops in step 0
   even when nothing would change (FR-34).
3. **Every change goes through `ShouldProcess`.** `-WhatIf` and `-Confirm` work for the whole run and for every
   function on its own (FR-71).
4. **External programs are called through wrappers.** WinGet and Neovim are invoked from exactly one function
   each, so unit tests can mock them and failures are handled in one place.
5. **Pins are data, not code.** Versions live in data files that code reads; documents and data are checked
   against each other by validation.
6. **Fail fast, then roll back.** The first failure stops the run, and anything the run changed is restored
   (FR-60, FR-61).

## Repository layout

| Path | Purpose |
|---|---|
| `src/bootstrap.ps1` | Entry point |
| `src/NeovimBootstrap.psd1` / `.psm1` | Module manifest and module with all functions |
| `src/ReleaseManifest.psd1` | Machine-readable Tier A and Tier B versions and WinGet IDs (mirrors COMPATIBILITY.md; ADR-018) |
| `src/zig-cc.cmd` | The C compiler that tree-sitter-cli uses to build parsers: calls Zig (COMPATIBILITY.md, known issue 6) |
| `src/config/` | The Neovim configuration that gets deployed (structure below; ADR-019) |
| `src/config/lazy-lock.json` | Plugin commit pins (mirrors PLUGINS.md) |
| `scripts/Invoke-Tests.ps1` | Runs the Pester suites |
| `scripts/Invoke-Validation.ps1` | Static checks, including documents-vs-data consistency |
| `tests/Unit/` | Unit tests; all external commands mocked |
| `tests/Integration/` | Integration tests; isolated temporary paths, external installs mocked |
| `tests/Compatibility/` | The release compatibility check (COMPATIBILITY.md) |
| `tests/Fixtures/` | Sample configs, sample PowerShell/Terraform/YAML files |
| `tests/EndToEnd/` | Real end-to-end tests run in Windows Sandbox (ADR-021) |
| `.github/workflows/pull-request.yml` | Runs validation and the Unit and Integration suites on every pull request (ADR-026) |
| `.github/workflows/module-cache.yml` | Fills the cache of Pester and PSScriptAnalyzer on `main` that the pull request checks use |
| `azure-pipelines.yml` | Release pipeline (owned by the project owner; ADR-022) |
| `docs/UPGRADING.md` | Upgrade guide, one section per major version |

### Where pins live

| Pin | Data file (enforced) | Document (reviewed) |
|---|---|---|
| Neovim, tree-sitter-cli, Tier B versions and WinGet IDs | `src/ReleaseManifest.psd1` | COMPATIBILITY.md |
| Plugin commits | `src/config/lazy-lock.json` | PLUGINS.md |
| Mason registry, Mason tool versions, tree-sitter parser list | `src/config/lua/config/pins.lua` | PLUGINS.md |

`Invoke-Validation.ps1` fails if any data file and its document disagree.

## Components

Functions are grouped by responsibility. Names are indicative; phases may refine them but must keep approved verbs
and the one-responsibility-per-function rule.

| Group | Example functions | Changes system? |
|---|---|---|
| Preflight | `Invoke-BootstrapPreflight` (step 0), `Test-IsElevated`, `Test-SupportedArchitecture`, `Test-WinGetAvailable`, `Get-ReleaseManifest`, `Confirm-NeovimDowngrade` (the FR-12 prompt), `Confirm-ConfigurationReplace` (the FR-33 prompt), `Test-SmartAppControl` and `Confirm-SmartAppControl` (the FR-51 prompt), `Test-SameVolume` (the different-drive check) | No |
| Wrappers | `Invoke-WinGet`, `Invoke-NeovimHeadless` | Depends on call |
| Detection | `Find-Executable` (ignores Store alias stubs), `Get-InstalledNeovimVersion`, `Get-DependencyStatus` | No |
| Installation | `Install-Dependency`, `Install-Neovim`, `Install-TreeSitterCli`, `Update-SessionPath` | Yes |
| Paths | `Get-NeovimPath` | No |
| Neovim running | `Test-NeovimRunning` (FR-34), `Wait-NeovimClosed` (the recheck before the first write, ADR-025), `Confirm-NeovimClosed` | No |
| Backup | `New-ConfigurationBackup`, `Test-ConfigurationBackup`, `Remove-EmptyBackupFolder` (ADR-028) | Yes (creates backups; removes only the empty folder of a failed backup) |
| Deployment | `Test-ConfigurationCurrent`, `Get-FileHashList`, `Install-NeovimConfiguration` | Yes |
| Plugins and tools | `Invoke-PluginRestore`, `Install-MasonTools`, `Install-TreeSitterParsers` | Yes |
| Verification | `Test-NeovimSetup` | No |
| Interrupted run | `Get-InterruptedBackup`, `Get-InterruptedRunRecovery` (what the recovery would do), `Confirm-InterruptedRunRecovery` (the FR-63 prompt) | No |
| Recovery | `Invoke-InterruptedRunRecovery` (FR-63) | Yes |
| Rollback | `Invoke-BootstrapRollback`, `Restore-ConfigurationBackup`, `Restore-NeovimVersion` | Yes |
| Orchestration | `Invoke-NeovimBootstrap` | Yes (via the functions above) |

## Execution flow

```text
bootstrap.ps1 [-WhatIf] [-Confirm] [-Force] [-AllowNeovimDowngrade]
  │
  0. Preflight (changes nothing; every check and approval that does not depend on an install)
  │    elevated? x64? WinGet present? manifest valid?
  │    previous run interrupted? → approval to recover from it (FR-63); the checks below then judge the
  │           configuration, plugin data, and Neovim version that the recovery restores
  │    shared dependencies (Tier B): detect each; any below minimum? (FR-22)
  │    Neovim: on PATH but not installed by WinGet? (FR-13); record current version;
  │            newer than pinned → approved by prompt or -AllowNeovimDowngrade? (FR-12)
  │    WinGet still offers every version this run would install?
  │    paths: stdpath('config') and stdpath('data') from the installed Neovim,
  │           or computed from the environment if Neovim is not installed (ADR-023)
  │    Smart App Control on, and a parser to build? → warn; continue, or stop to turn it off first (FR-51)
  │    configuration identical to release? if not, and an existing configuration or plugin data exists:
  │           live folder, existing or not yet created, on a different drive from the backup folder?
  │           approval (FR-33)?
  │    Neovim running? (FR-34, every run) ───────────────────────────────── any fails ──► stop, exit 3
  │
  │  Recovery, only after an interrupted run ─ keep the partial state, restore the backup and the previous
  │                                            Neovim, mark the backup resolved (ROLLBACK.md)
  │
  1. Shared dependencies (Tier B) ─ install tested version of each missing one; refresh session PATH
  2. Neovim (Tier A) ─ install pinned version if absent, older, or newer and approved in step 0
  │                    (a newer one is uninstalled first if WinGet refuses to replace it, ADR-036)
  3. tree-sitter-cli (Tier A) ─ install pinned version if needed
  │
  4. Resolve paths ─ ask the installed Neovim for stdpath('config') and stdpath('data');
  │                  if Neovim is not installed (-WhatIf), use the paths computed in step 0
  5. Existing configuration ─ Neovim running? (FR-34 recheck, before the first write) → wait for it to close (ADR-025)
  │                           identical to release? → skip to step 7 (repair, if needed, after the recheck)
  │                           otherwise: back up by move + verify (ROLLBACK.md), approved in step 0
  6. Deploy configuration
  7. Plugins and tools ─ Lazy! restore → Mason tools at pinned versions → tree-sitter parsers
  8. Verify ─ headless Neovim loads the configuration without errors
  │
  ▼
  success → exit 0
```

### On failure

| Failed in step | What is restored | Exit code |
|---|---|---|
| 0 (any check fails, or an approval is declined or not given) | Nothing changed | 3 |
| Recovery from an interrupted run | Nothing further; the partial state and the interrupted run's backup are both kept | 2 |
| 1 | Tier B installs are kept (never uninstalled) and listed in the summary; nothing else changed | 1 |
| 2–3 | Previous Neovim version reinstalled if step 2 changed it (FR-61); Tier B installs kept | 1, or 2 if restore fails |
| 5 (Neovim started after step 0 and not closed: cancelled, or unattended run) | Nothing moved; previous Neovim reinstalled if changed; Tier B installs kept | 1, or 2 if restore fails |
| 5 (backup failed or not verified) | Moved items moved back and verified; nothing deployed | 1, or 2 if moving back fails |
| 6–8 | Configuration and plugin data restored from backup (FR-60); previous Neovim reinstalled if changed | 1, or 2 if restore fails |

A completed recovery from an interrupted run is kept when a later step fails; that step's rollback returns to the
recovered state (ADR-032).

Two things that a failed run installed are left in place, and reported in the summary and the log (ADR-034):

- **tree-sitter-cli**, if step 3 installed it and a later step fails. The version found before is not reinstalled.
- **The configuration and plugin data of a run that made no backup** (a first install, or a repair of the plugin
  data), if steps 6–8 fail. Nothing of the user's was replaced; the next run continues from there.

Before rollback moves, copies, or reinstalls anything, it checks that Neovim is closed (FR-34). An interactive run
asks the user to close it and waits; a cancel or an unattended run stops with exit 2 before rollback touches
anything (ADR-025).

### Exit codes (NFR-09)

| Code | Meaning |
|---|---|
| 0 | Success, including "nothing to change" and `-WhatIf` runs |
| 1 | Failed; nothing was changed, or every change was rolled back successfully. Shared (Tier B) dependencies installed earlier in the run are kept (ADR-028) and listed in the summary, and a completed recovery from an earlier run is kept (ADR-032). tree-sitter-cli, and files that no backup covers, are left in place and reported (ADR-034) |
| 2 | Failed **and** rollback failed, or recovery from an interrupted run failed; manual recovery needed (see ROLLBACK.md) |
| 3 | Stopped before changing anything: unmet precondition or approval not given |

## Key mechanisms

### Path resolution (FR-30, NFR-03)

- When Neovim is installed, its own `stdpath('config')` and `stdpath('data')` are the source of truth, queried
  via `Invoke-NeovimHeadless`. This respects any `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, or `NVIM_APPNAME` the user
  has set.
- When Neovim is not installed (for example, a `-WhatIf` run on a fresh machine, or the checks in step 0 before
  Neovim is installed), the paths are computed from the environment the same way Neovim computes them (ADR-023):
  - application name: `NVIM_APPNAME` if set, otherwise `nvim`;
  - config: `%XDG_CONFIG_HOME%\<name>` if `XDG_CONFIG_HOME` is set, otherwise `%LOCALAPPDATA%\<name>`;
  - data: `%XDG_DATA_HOME%\<name>-data` if `XDG_DATA_HOME` is set, otherwise `%LOCALAPPDATA%\<name>-data`.
- Defaults when nothing is overridden: config `%LOCALAPPDATA%\nvim`, data `%LOCALAPPDATA%\nvim-data`.
- A Compatibility-suite test confirms the computed paths match Neovim's own answer for the same environment.
- Bootstrapper state: `%LOCALAPPDATA%\nvim-bootstrap\` (backups per ADR-016).
- No path is ever built from a literal user name or drive letter.

### `-WhatIf`, approval, and `-Force` (FR-33, FR-71)

- Every state-changing function uses `[CmdletBinding(SupportsShouldProcess)]` and calls `$PSCmdlet.ShouldProcess`
  before each change.
- Overwriting an existing configuration also requires `$PSCmdlet.ShouldContinue` (an interactive prompt) unless
  `-Force` is given.
- The approval is asked in step 0, before anything is installed. In a non-interactive session without `-Force`, the
  run stops in step 0 with exit code 3.
- Recovering from an interrupted run (FR-63) is approved the same way, also in step 0: a prompt, or `-Force`. It
  is a separate prompt: accepting one does not accept the other. A `-WhatIf` run asks neither; it reports the recovery and changes nothing.
- Installing an older pinned Neovim over a newer one (FR-12) has its own approval: the prompt, or
  `-AllowNeovimDowngrade` for unattended runs. It includes uninstalling the newer version, which the prompt says
  (ADR-036). `-Force` does not approve it. Without either, the run stops in step 0
  with exit code 3. A `-WhatIf` run does not ask this prompt: it reports that the downgrade would need approval and
  continues.
- If Neovim is opened after step 0, an interactive run pauses at the FR-34 recheck and before rollback until the
  user closes it (ADR-025). This pause is not an approval: `-Force` and non-interactive sessions never pause and
  fail instead (exit 1 at the recheck, exit 2 at rollback).
- A `-WhatIf` run performs all detection steps and reports every change it would make, but changes nothing.

### Error handling (NFR-05)

- `$ErrorActionPreference = 'Stop'` inside the module; errors are never silenced with `SilentlyContinue` except
  where a "not found" result is expected and handled explicitly.
- The orchestrator wraps each step; on failure it records which step failed and why, triggers rollback, and
  returns the exit code from the table above.
- External programs: the wrapper checks `$LASTEXITCODE` and turns a non-zero code into a terminating error that
  includes the command and code. Known benign WinGet codes (such as "already installed") are named explicitly,
  never matched broadly.

### Run log (FR-80)

- Each run writes a log to `%LOCALAPPDATA%\nvim-bootstrap\logs\<timestamp>.log`: release version, every detection
  result, every change made, the backup path, any failure with its step, and every rollback action.
- The log path is printed at the end of the run, especially for exit code 2, so manual recovery can start from it.
- Logs are never deleted automatically. A `-WhatIf` run writes no log, because it must change nothing.
- The log is created before the step 0 checks, so a run that stops in step 0, including a run without
  administrator rights, still records why.
- `<timestamp>` is the run's start in local time, `yyyy-MM-ddTHH-mm-ss` (the same form as backup folders in
  ROLLBACK.md). An existing log is never overwritten: if the name is already in use, the run stops with an error.
- The file is UTF-8 without a BOM. Each line is `<yyyy-MM-dd HH:mm:ss> <LEVEL> <text>`, with the level `INFO`,
  `WARNING`, or `ERROR` padded to seven characters, for example `2026-11-25 14:03:07 INFO    Release 1.0.0`. Every
  line of a multi-line message carries the same prefix.

### Session PATH refresh

After WinGet installs a program, `Update-SessionPath` rebuilds the current process's `PATH` from the machine and
user environment values so later steps can find it. It never writes to the persistent environment.

## Neovim configuration (`src/config`)

Split into Lua modules (ADR-019). lazy.nvim loads every file in `lua/plugins/` as a plugin spec.

| Path | Contents |
|---|---|
| `init.lua` | Loads `config.options`, `config.keymaps`, then `config.lazy` |
| `lua/config/options.lua` | Editor options |
| `lua/config/keymaps.lua` | Key mappings not owned by a plugin |
| `lua/config/lazy.lua` | Clones lazy.nvim at its locked commit (bootstrapper runs only) and starts it with the settings below |
| `lua/config/pins.lua` | Mason registry tag, Mason tool versions, tree-sitter parser list (the only place they are written) |
| `lua/plugins/lsp.lua` | nvim-lspconfig, mason.nvim, mason-lspconfig.nvim |
| `lua/plugins/completion.lua` | blink.cmp |
| `lua/plugins/treesitter.lua` | nvim-treesitter |
| `lua/plugins/formatting.lua` | conform.nvim |
| `lua/plugins/linting.lua` | nvim-lint |
| `lua/plugins/explorer.lua` | neo-tree.nvim (with plenary.nvim, nui.nvim) |
| `lua/plugins/git.lua` | gitsigns.nvim |
| `lua/plugins/editing.lua` | nvim-autopairs |
| `lazy-lock.json` | Plugin commit pins |

Every plugin in PLUGINS.md except lazy.nvim appears in exactly one `lua/plugins/` file; lazy.nvim is cloned and
started by `lua/config/lazy.lua`. Deployment and backup treat `src/config/` as one unit.

- lazy.nvim is cloned at the commit recorded in `lazy-lock.json`, then manages every other plugin.
- lazy.nvim settings: update checker disabled, luarocks support disabled, lockfile kept in the config directory.
- Language servers are configured with Neovim's built-in `vim.lsp.config` / `vim.lsp.enable`; the deprecated
  `require('lspconfig').<server>.setup()` style is not used.
- The PowerShell language server runs on Windows PowerShell 5.1 (`powershell.exe`), using the Mason-installed
  PowerShell Editor Services bundle. Its execution policy is set for that process only (ADR-029).
- **The bootstrapper is the only installer.** Plugins, Mason tools, and parsers are installed during step 7 in
  headless Neovim. Opening the editor normally never downloads or updates anything.
- **lazy.nvim itself is cloned only by the bootstrapper.** `lua/config/lazy.lua` clones it only when the
  bootstrapper's headless runs set an environment variable that says so. On a normal start without lazy.nvim, it
  skips plugin loading and shows a clear message telling the user to rerun the bootstrapper. The rest of the
  configuration must not error when plugins are absent (for example, plugin setup calls are guarded), so the editor
  stays usable.
- **No Nerd Font is assumed** (nvim-web-devicons is excluded). Every plugin UI, including neo-tree icons and
  blink.cmp completion kinds, must render with standard fonts.

### Editor defaults (1.0.0)

Approved 2026-11-25. Everything not listed keeps Neovim's default.

| Area | Setting |
|---|---|
| Leader key | Space (set before lazy.nvim loads) |
| Line numbers | Absolute on the cursor line, relative elsewhere (`number`, `relativenumber`) |
| Clipboard | System clipboard (`clipboard=unnamedplus`) |
| Undo | Persistent (`undofile`); stored under `stdpath('state')`, never backed up or touched by the bootstrapper |
| Search | Case-insensitive unless the pattern has a capital (`ignorecase`, `smartcase`) |
| Indentation | Spaces; PowerShell 4, Terraform/HCL 2, YAML 2 (matching their formatters) |
| Formatting | On save for PowerShell, Terraform (including `.hcl` files), and YAML; also `<leader>f` to format manually |
| Linting | When a file is opened and after each save |
| Colorscheme | Neovim default |

| Mapping | Action |
|---|---|
| `<leader>e` | Toggle the file explorer (neo-tree) |
| `<leader>f` | Format the current buffer |
| `[c` / `]c` | Go to the previous / next Git change (gitsigns.nvim); in a diff window, the previous / next difference, as built in |
| Neovim built-ins | Language server actions use Neovim 0.12 defaults: `K` hover, `grn` rename, `gra` code action, `grr` references, `gri` implementation, `[d` / `]d` diagnostics. No custom mappings duplicate them. |
| Plugin defaults | blink.cmp `default` keymap preset |

## Testing approach

| Layer | What it covers | External effects |
|---|---|---|
| Unit | Each function's logic, including failure, idempotency, and `-WhatIf` paths | None; WinGet, Neovim, and file system effects mocked |
| Integration | Full orchestrator runs: fresh install, rerun, upgrade, injected failures and rollback | Real file operations in isolated temporary folders; WinGet mocked |
| Compatibility | The release compatibility check (COMPATIBILITY.md) | Real headless Neovim with an isolated profile (`LOCALAPPDATA`/`XDG_*` pointed at a temporary folder) |
| End-to-end | Real installs, Neovim downgrade and rollback, interrupted runs, fresh-machine runs | Windows Sandbox only; discarded after each run (ADR-021) |

No test touches the user's real Neovim configuration or data. Tests run on Windows PowerShell 5.1 with Pester 5.9.1
(ADR-013).

## Risks

- **Elevated file creation (ADR-006).** Configuration and plugin files are written by an elevated process.
  Confirmed in Windows Sandbox on 2026-12-29 (Windows 10.0.26100, scenario `Unelevated`): a Neovim without administrator
  rights and with medium integrity loads the configuration, every plugin, a parser, and Mason tools with no messages,
  and the user may write every file and folder of the configuration, plugins, Mason, and parsers.
- **Headless installs are slow.** Building parsers and installing Mason tools can take minutes; steps need
  explicit timeouts and clear progress output.

## Open questions

None.
