# Compatibility

Supported platform, pinned and minimum versions of everything outside Neovim's plugin set, and the check that
proves a release works out of the box.

- Plugins, Mason tools, and tree-sitter parsers: [PLUGINS.md](PLUGINS.md)
- Why the versions are managed this way: [DECISIONS.md](DECISIONS.md) (ADR-001, ADR-004, ADR-007)

**Release:** 1.0.0 (unreleased) · **Versions selected:** 2026-11-25

## Platform

| Item | Supported | Reference |
|---|---|---|
| Operating system | Windows 11 | NFR-01 |
| CPU architecture | x64 only | NFR-08, ADR-012 |
| Bootstrapper runtime | Windows PowerShell 5.1, elevated session | NFR-01, NFR-02, ADR-006 |
| Package manager | WinGet (assumed present) | REQUIREMENTS.md assumptions |

## Tier A — release-owned, exact versions

Installed at exactly these versions, for the whole machine (ADR-031). A different version is a different release
(ADR-002).

| Component | WinGet ID | Version | Notes |
|---|---|---|---|
| Neovim | `Neovim.Neovim` | **0.12.6** | Machine-scope MSI. WinGet also installs its dependency `Microsoft.VCRedist.2015+.x64`. |
| tree-sitter-cli | `tree-sitter.tree-sitter-cli` | **0.27.2** | nvim-treesitter `main` requires ≥ 0.26.1, installed from a package manager, not npm. |
| Mason registry and tools | — (installed by Mason) | See PLUGINS.md | Pinned per ADR-009. |

## Tier B — shared, tested minimum

If missing, the bootstrapper installs the **tested** version, for the whole machine (ADR-031). If present at or above the **minimum**, it is left
unchanged. If below the minimum, the bootstrapper stops (FR-21, FR-22).

| Component | WinGet ID | Minimum | Tested | Minimum comes from |
|---|---|---|---|---|
| Git | `Git.Git` | 2.19.0 | 2.56.1 | lazy.nvim (partial clone support); also used by mason.nvim, blink.cmp, gitsigns.nvim |
| Node.js | `OpenJS.NodeJS.LTS` | 22.13.0 | 26.13.1 | yaml-language-server 2.0.0 (`engines.node`); prettier 3.10.1 needs only ≥ 14 |
| Python | `Python.Python.3.14` | 3.10 | 3.14.10 | yamllint 1.38.0 (`requires_python`) |
| Terraform CLI | `Hashicorp.Terraform` | 1.0.0 | 1.17.2 | Used for `terraform fmt`; no pinned tool states a minimum, so 1.0.0 (first release with Terraform's language stability guarantees) |
| Zig (C compiler) | `zig.zig` | 0.17.1 | 0.17.1 | ADR-014; minimum equals tested, because no older version was tested |

PowerShell 7 is not needed. The bootstrapper and the PowerShell language server inside Neovim both run on Windows
PowerShell 5.1 (ADR-029).

## Built into Windows 11

Used as-is; never installed or replaced by the bootstrapper.

| Component | Used by | Notes |
|---|---|---|
| `curl.exe` | nvim-treesitter, mason.nvim, blink.cmp | In Windows PowerShell 5.1, `curl` is an alias for `Invoke-WebRequest`; code must call `curl.exe` explicitly. |
| `tar.exe` | nvim-treesitter, mason.nvim | Windows ships bsdtar (3.8.9 on the test device); mason.nvim documents GNU tar, which is not needed (ADR-015). |
| Windows PowerShell 5.1 | Bootstrapper, PowerShell language server | The editor checks every PowerShell script as 5.1: syntax that only PowerShell 7 has is reported as an error (ADR-029). |

## Development tools

| Component | Version | Reference |
|---|---|---|
| Pester | 5.9.1 exactly, CurrentUser scope | ADR-013, NFR-07 |
| PSScriptAnalyzer | 1.25.0 exactly, CurrentUser scope | ADR-027, NFR-07 |
| WinGet in Windows Sandbox | 1.30.320 exactly, installed only in the sandbox (`tests/EndToEnd/WinGet.psd1`) | ADR-021 |

## Release compatibility check

A pin set is **known good** only after this check passes on the reference test device. It is the gate for every
release (ADR-001), and is the definition of "works out of the box."

Run against the full pinned set, on the Tier A Neovim version, in an isolated profile that never touches the
user's real configuration, and with Smart App Control off (known issue 7):

1. **Install from scratch:** lazy.nvim restores every plugin at its locked commit with no errors; Mason installs
   every pinned tool at its pinned version; every listed tree-sitter parser builds.
2. **Clean health checks:** `:checkhealth` reports no errors for lazy, mason, nvim-treesitter, vim.lsp, and the
   clipboard provider.
3. **Language support works** on a sample PowerShell, Terraform, and YAML file each:
   - the language server attaches;
   - tree-sitter highlighting is active;
   - the formatter runs and changes a deliberately misformatted sample;
   - the linter reports a deliberately introduced problem.
4. **Plugins load:** every plugin in PLUGINS.md loads without errors or deprecation warnings at startup;
   blink.cmp uses its prebuilt Rust fuzzy matcher (not the Lua fallback).
5. **No drift:** after the run, `lazy-lock.json` is unchanged and matches PLUGINS.md.

How the check is automated is defined in the phase documents (Phase 05 builds it; Phase 07 runs it for release).

## Reference test device

The device the first release is verified on (ADR-012). Recorded so results can be reproduced.

| Item | Value |
|---|---|
| OS (2026-12-27) | Windows 11 Pro 10.0.26300, x64 |
| Windows PowerShell | 5.1.26100 |
| Installed for the whole machine (2026-12-27) | Neovim 0.12.6, Git 2.56.1, Node.js 26.13.1, Python 3.14.10, Terraform 1.17.2, Zig 0.17.1, tree-sitter-cli 0.27.2 |
| Windows Sandbox (2026-12-28) | Enabled (optional feature `Containers-DisposableClientVM`), for the end-to-end tests (ADR-021) |
| Not installed (2026-12-27) | PowerShell 7 |
| Also present | 7-Zip 26.06 (not used, ADR-015); Visual Studio Build Tools 2026 (MSVC; see known issue 6) |

This is the main device that runs the bootstrapper, so it is kept at the tested versions in the tables above. When a
release changes a tested version, update the device; do not work around an older version on it. The
"present and acceptable, leave unchanged" path (FR-21) is covered by the unit tests.

## Windows PowerShell 5.1 coding constraints

Code must run on Windows PowerShell 5.1. Not available or behaving differently in 5.1:

- No pipeline chain operators (`&&`, `||`), ternary (`? :`), null-coalescing (`??`, `??=`), or null-conditional
  (`?.`, `?[]`) operators.
- No `ForEach-Object -Parallel`, `ConvertFrom-Json -AsHashtable`, or `Join-Path -AdditionalChildPath`.
- No `$IsWindows` / `$IsLinux` automatic variables.
- `Set-Content` / `Add-Content` default to the ANSI code page, and `-Encoding UTF8` writes a BOM. Files the
  bootstrapper writes (including Lua configuration) must be written as UTF-8 **without** a BOM, e.g. with
  `[System.IO.File]::WriteAllText` and `New-Object System.Text.UTF8Encoding $false`.
- `curl` is an alias for `Invoke-WebRequest`; use `curl.exe`.

## Known compatibility issues

To be resolved in the phase that owns them; none may be worked around silently.

1. **7-Zip is not on PATH.** mason.nvim looks for `7z` on PATH, but the 7-Zip installer does not add itself there.
   **Resolved (Phase 05):** no pinned tool needs 7-Zip, so it is not a dependency (ADR-015).
2. **Python Store alias.** Windows can provide a `python.exe` App Execution Alias that opens the Microsoft Store
   instead of running Python. Detection must not treat that stub as an installed Python (Phase 03). Detection ignores
   every App Execution Alias, as nothing is assumed to come from the Microsoft Store (REQUIREMENTS.md, Assumptions).
3. **PATH refresh.** Programs installed by WinGet during a run are not on the current session's PATH until it is
   refreshed (Phase 03).
4. **Old versions disappearing from WinGet.** Installing a tested version, and reinstalling a previous Neovim on
   rollback (FR-61), rely on WinGet still offering that version. Failure to find it must be reported clearly
   (Phase 03/06).
5. **lazy.nvim and luarocks.** lazy.nvim enables luarocks support by default. No approved plugin needs it, so it
   must be disabled to keep health checks clean. **Resolved (Phase 05):** `lua/config/lazy.lua` turns it off, and
   `:checkhealth lazy` reports no errors.
6. **tree-sitter-cli does not find Zig.** tree-sitter-cli chooses its compiler with the Rust `cc` crate, which on
   Windows looks only for MSVC unless the `CC` environment variable names another compiler. Installing Zig is
   therefore not enough (ADR-014). **Resolved (Phase 05):** the bootstrapper selects it for Neovim only, as chosen
   below, and the release compatibility check confirms that Zig built the parsers. Observed on
   the reference test device on 2026-12-25 with the tested versions and one sample parser (JSON):
   - `CC` set to `zig cc` fails: the `cc` crate adds `--target=x86_64-pc-windows-msvc`, a name Zig rejects
     (`UnknownOperatingSystem`). Adding a `-target` option to `CC` does not help.
   - `CC` set to the path of a small wrapper script that changes that name to `x86_64-windows-gnu` and calls `zig cc`
     works. **Chosen:** `Install-TreeSitterParsers` sets `CC` to `src/zig-cc.cmd` for the one Neovim start that builds
     parsers. All four pinned parsers build with it and highlight.
   - Without `CC`, the build succeeds with MSVC, because this device has Visual Studio Build Tools. A successful
     parser build here proves nothing about Zig unless the check also confirms which compiler ran.
7. **Smart App Control can block parsers.** When it is on, Windows may refuse to load a parser that was just built
   (error 4551; event 3077 in the CodeIntegrity log), whichever compiler built it. The run reports the parser and
   continues (FR-50, FR-51, ADR-030).
8. **Long paths can block a second parser build.** The terraform and hcl parsers come from a repository with very long
   file names. When a path in Neovim's cache folder passes 260 characters, nvim-treesitter cannot delete the file after
   the build, and the next build of that parser fails (`EPERM`). **Resolved (Phase 05):** `Install-TreeSitterParsers`
   sets `XDG_CACHE_HOME` to a new, empty folder (`nvb-` and four characters) for the one Neovim start that builds
   parsers. The folder is in the user's own `XDG_CACHE_HOME`, or in the temporary folder without one. It is not deleted
   (ADR-028); on the reference test device a build of all four parsers left at most 0.33 MB (2026-12-27).

## Open questions

None.
