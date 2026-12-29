# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Primary rules

@AGENTS.md

AGENTS.md is the authoritative rule set: document hierarchy, phase workflow (tests first → confirm they fail for the right reason → smallest change), safety rules, and the end-of-phase completion report. Do not duplicate its rules here. Keep all Markdown files UTF-8 (no BOM) so they stay searchable.

## Project state

Phase 01 (foundation) is complete and produced all governing documents. Phase 02 (test framework) is complete. Phase 03 (Neovim and dependency installation) is complete: steps 0-3 of the execution flow run through `src/bootstrap.ps1` and `Invoke-NeovimBootstrap` (preflight, Tier B dependencies, Neovim, tree-sitter-cli, run log), and the acceptance `-WhatIf` runs on the reference test device passed (#50). Phase 04 (configuration deployment and backup) is complete: steps 4-6 (paths, the FR-34 recheck, backup by move with verification, deployment) run in `Invoke-NeovimBootstrap` after the step 0 checks and configuration approval, `src/config/` held a minimal configuration, kept at LF line endings by `.gitattributes`, and the acceptance `-WhatIf` run on the reference test device passed (#78). Phase 05 (plugin management) is complete: steps 7-8 (plugins, Mason tools, tree-sitter parsers, and the startup check, with repair mode) run in `Invoke-NeovimBootstrap`, `src/config/` holds the full configuration, and the release compatibility check on the reference test device passed (#110). Phase 06 (integration, recovery, and rollback) is complete: a failed run is rolled back and an interrupted run is recovered from in `Invoke-NeovimBootstrap`, and all eight end-to-end scenarios passed in Windows Sandbox (#165). Phases 02–06 have complete plans; the Phase 07 plan is a work in progress with open questions that must be resolved with the project owner before it begins. When an authoritative document is empty or silent, report the gap and ask — do not invent its content.

Concepts that shape almost every change:

- **Each release is a frozen, tested collection** of Neovim, plugin, and tool versions (ADR-001). Never update plugins or tools in place; lazy.nvim is only ever run with `restore`.
- **Pins live in data files and are mirrored in documents** (ADR-018): `src/ReleaseManifest.psd1` ↔ COMPATIBILITY.md, `src/config/lazy-lock.json` and `src/config/lua/config/pins.lua` ↔ PLUGINS.md. Change both together; validation fails if they disagree.
- **Changed decisions are superseded in DECISIONS.md**, never edited away or deleted.

## Phases

Work only on the phase the user explicitly selects, and stop at its boundary (`plans/PHASE-XX-*.md`). Each phase is a
GitHub milestone; its open issues are the remaining work (see "GitHub workflow" below):

01 foundation & architecture → 02 Pester test framework → 03 Neovim installation (WinGet) → 04 configuration deployment & backup → 05 plugin management (lazy.nvim) → 06 integration, recovery & rollback → 07 release & maintenance.

`plans/ROADMAP.md` assigns every requirement and open item to a phase. The repository layout, execution flow, exit codes, and editor defaults are in `docs/ARCHITECTURE.md`.

## GitHub workflow

Rules are in AGENTS.md ("Work Tracking (GitHub)"); this is how to carry them out with `gh`. The repository is
`lgwarlick/nvim-bootstrap-windows` (public).

```sh
gh issue list --milestone "<milestone>" --state open          # remaining work in a phase
gh issue list --label needs-decision                           # waiting on the owner
gh issue view <number> --comments                              # read an issue before starting
gh issue develop <number> --checkout                           # create and check out the linked branch
gh issue create --title "<title>" --body "<body>" --milestone "<milestone>" \
  --label "source:agent,phase:XX,type:<type>"                  # file discovered work
gh pr create --title "<title>" --body "Closes #<number> ..."   # body includes the completion report
gh pr merge --auto --squash                                    # only where AGENTS.md allows auto-merge
gh pr checks                                                   # status of required checks
```

Before acting on an issue, confirm its author is the owner (`gh issue view <number> --json author`).

Issue forms in `.github/ISSUE_TEMPLATE/` apply only in the browser. When filing with `gh issue create --body`, use
the same headings as the matching form (task, decision, or bug), and follow `.github/pull_request_template.md` for
pull request bodies.

## Commands

Run from the repository root in Windows PowerShell 5.1 (`powershell.exe`, not `pwsh`). The runner imports
Pester 5.9.1 exactly and exits 0 (all passed), 1 (a failure), or 2 (could not start, or no tests selected).

```powershell
scripts\Invoke-Tests.ps1                                    # default: Unit and Integration suites
scripts\Invoke-Tests.ps1 -Suite All                         # Unit, Integration, and Compatibility
scripts\Invoke-Tests.ps1 -Suite Unit                        # one suite (Unit, Integration, or Compatibility)
scripts\Invoke-Tests.ps1 -Path tests\Unit\Invoke-Tests.Tests.ps1                     # one file
scripts\Invoke-Tests.ps1 -TestName 'Get-TestRunPath.selects only the named suite'    # one test (wildcards allowed)
scripts\Invoke-Tests.ps1 -IncludeNotImplemented             # also run tests tagged NotImplemented
scripts\Invoke-Tests.ps1 -ResultPath TestResults\results.xml  # also write NUnit XML (ignored by git)
```

`-TestName` matches the full name: Describe, Context, and It names joined by `.`. Tests written ahead of their
implementation are tagged `NotImplemented` and are excluded by default (see PHASE-02-tests.md).

```powershell
scripts\Invoke-Validation.ps1                               # static checks over the repository
```

Validation runs every check and prints `PASS` or `FAIL` for each, listing failures as `<file>:<line>: <message>`; in
GitHub Actions each failure is also an `::error` annotation on the pull request's file and line.
Checks: PowerShell 5.1 syntax (parsed with the 5.1 parser), PSScriptAnalyzer 1.25.0 with the default rules (ADR-027;
files under `tests/` use `tests/PSScriptAnalyzerSettings.psd1`; suppress anything else per function with a
`Justification`), no hardcoded user-profile paths in PowerShell, Lua, and JSON files, UTF-8 without BOM for Markdown, PowerShell, and Lua files, LF line endings (no CRLF) for every file under `src/config/`, relative Markdown links (and anchors) that
resolve, and FR-, NFR-, and ADR- references (in Markdown, PowerShell, Lua, and YAML files) that name an ID defined in
REQUIREMENTS.md or DECISIONS.md (build a deliberately undefined ID from parts in tests), and that
`src/ReleaseManifest.psd1` matches the release version and Tier A and Tier B tables in COMPATIBILITY.md, that
`src/config/lazy-lock.json` matches the plugin tables in PLUGINS.md, that every plugin in those tables except lazy.nvim
is in exactly one file under `src/config/lua/plugins/` and no other plugin is, that `src/config/lua/config/pins.lua` matches the
Mason registry, Mason tools, and tree-sitter parsers in PLUGINS.md, and that no
PowerShell file under `src/` deletes files (`Remove-Item` and its aliases, `[IO.File]::Delete`, `[IO.Directory]::Delete`) outside
`Remove-EmptyBackupFolder`, the one allowed exception (ADR-028). It exits 0 (all passed), 1
(a check failed), or 2 (not running in Windows PowerShell 5.1, or the root folder is missing). New checks are added
to `Get-ValidationCheck` in the script.

Shared test helpers are in `tests/TestHelpers.psm1`. Integration tests that use Neovim or bootstrapper paths call
`Enter-TestSandbox -TestDrivePath $TestDrive` first, `Assert-TestSandbox` (the isolation guard) before doing anything,
and `Exit-TestSandbox` in `AfterEach` or `AfterAll`. `tests/Integration/FakeMachine.ps1` (dot-sourced) fakes only the
external programs, so a full run uses the real module; `Get-FileSnapshot` and `Get-LostFile` prove that no user file was lost.
`New-PreviousRelease` creates an earlier release for upgrade tests from the pins in `tests/Fixtures/PreviousRelease.psd1`;
it fails when one of them equals the current pin, so choose an older one there after a pin change.

End-to-end tests run in Windows Sandbox: `tests\EndToEnd\Invoke-EndToEndTest.ps1 -Scenario <name>` (see
[tests/EndToEnd/README.md](tests/EndToEnd/README.md)). They open a window on this machine, so ask before running one.

Every pull request runs validation and the Unit and Integration suites in GitHub Actions
(`.github/workflows/pull-request.yml`, ADR-026). See the result with `gh pr checks`, and the log of a failed run with
`gh run view <run-id> --log-failed`.

## Environment notes

- Target is Windows PowerShell 5.1. See COMPATIBILITY.md ("Windows PowerShell 5.1 coding constraints") for disallowed syntax and 5.1 pitfalls (BOM on `-Encoding UTF8`, `curl` alias).
- Pester 5.9.1 (ADR-013) and PSScriptAnalyzer 1.25.0 are installed in CurrentUser scope on this host, side by side with the Windows-inbox Pester 3.4.0. Do not install, upgrade, or remove modules without approval.
- This machine is the reference test device (COMPATIBILITY.md). Any change to it — installing programs, enabling Windows Sandbox, touching the real Neovim configuration — needs explicit approval. Destructive and real-install tests run only in Windows Sandbox (ADR-021).
- Neovim is installed via WinGet, which is assumed to be present.
- `azure-pipelines.yml` belongs to the project owner; do not edit it unless asked.
- Development branches are named after their issue (`<number>-<short-description>`) and deleted after merging;
  releases are tags on `main` (ADR-022). Git warns that LF will be replaced by CRLF on commit; this is expected on this host.
