# Backup and Rollback

How the bootstrapper protects the user's existing Neovim setup and restores it when a run fails.

Requirements: FR-32, FR-33, FR-60, FR-61, FR-62, FR-63, FR-80. Decisions: ADR-028 (scope and method), ADR-016
(location), ADR-032 (interrupted runs), ADR-033 (parser revision files), ADR-034
(what a failed run leaves in place).
Where these steps sit in the run: [ARCHITECTURE.md](ARCHITECTURE.md#execution-flow).

## Guarantees

1. Nothing is overwritten until it has been backed up, the backup verified, and approval given.
2. Nothing is deleted. Replaced files are moved into a backup; files from a failed run are moved into that
   backup's `failed\` folder, and files from an interrupted run into a recovery folder, never discarded. The one
   exception: after a failed backup is moved back and verified, its folder, then holding only `manifest.json` and
   empty folders, is removed (ADR-028).
3. Backups are never deleted automatically (FR-62).
4. Neovim and shared dependencies are never uninstalled, with one exception: if WinGet cannot install an older Neovim
   over a newer one, the newer one is uninstalled immediately before the older one is installed. This happens only
   during rollback or recovery, or after the user approved the downgrade (FR-12, ADR-036).
5. Restoring is idempotent: running a restore again with the same backup produces the same result.

## What is backed up

A run backs up **only what it is about to replace**, as one set:

| Item | Live location (default) | Why |
|---|---|---|
| Configuration | `stdpath('config')` — `%LOCALAPPDATA%\nvim` | Replaced by deployment (step 6) |
| Plugins | `stdpath('data')\lazy` | Replaced by plugin restore (step 7) |
| Mason tools | `stdpath('data')\mason` | Replaced by Mason installs (step 7) |
| Tree-sitter parsers, their revision files, and queries | `stdpath('data')\site\parser`, `stdpath('data')\site\parser-info`, `stdpath('data')\site\queries` | Replaced by parser installs (step 7) |

Not touched and not backed up: anything else under `stdpath('data')`, such as shada history, undo files, swap
files, and logs. These belong to the user's editing sessions, not to the release.

Live locations come from Neovim's `stdpath()` (ARCHITECTURE.md, Path resolution).

### When a backup is made

- **Configuration already matches the release, and plugin data is current:** no backup; nothing is replaced (FR-70).
- **Configuration already matches, but plugin data is missing or incomplete:** step 7 repairs it in place by adding
  what is missing. Nothing existing is replaced, so no backup is needed. Like every write, repair runs only while
  Neovim is closed (FR-34).
- **Anything else** (first install over a user's own config, or upgrading from an older release): all items above
  that exist are backed up together, after approval. If none exist (a fresh machine), there is no backup.

**If a run without a backup fails**, there is nothing to restore. What it had already installed stays in place, and the
summary and the log say so (ADR-034). The next run continues from there: it adds missing plugin data, or, if the
configuration was only partly deployed, backs everything up after approval and installs it again.

## Backup layout

```text
%LOCALAPPDATA%\nvim-bootstrap\
├── backups\
│   ├── 2026-11-25T14-03-07\          one folder per backup (local time, sortable, no ':' characters)
│   │   ├── manifest.json
│   │   ├── config\                   former stdpath('config')
│   │   ├── data\
│   │   │   ├── lazy\
│   │   │   ├── mason\
│   │   │   └── site\parser\, site\parser-info\, site\queries\
│   │   └── failed\                   only if a restore happened: the failed run's files, kept for diagnosis
│   │       └── 2026-11-25T14-09-30\  one folder per restore, laid out like the backup (config\, data\)
│   └── 2026-11-26T09-10-11-recovery\ only after an interrupted run: the partial state it left (FR-63)
└── logs\
    └── 2026-11-25T14-03-07.log       run log for the same run (FR-80)
```

### `manifest.json`

| Field | Contents |
|---|---|
| `schemaVersion` | Manifest format version (starts at 1) |
| `createdAt` | Timestamp |
| `bootstrapperRelease` | Release that made the backup, e.g. `1.0.0` |
| `previousNeovimVersion` | Neovim version found before the run, or `null` if none was installed |
| `items` | One entry per backed-up item: name, original path, whether it existed, file list |
| `leftInPlace` (per item) | `true` if a restore found that the interrupted backup had never moved this item, so it was left where it was; absent otherwise |
| `files` (per item) | Relative path and size of every file; SHA-256 hash for configuration files |
| `status` | `created` → `verified` → (`restored` if a rollback or a recovery used it) |
| `runCompleted` | Timestamp set when the run that made this backup finishes (success or completed rollback); absent if the run was interrupted or its rollback failed (FR-63) |
| `resolvedAt` | Timestamp set when a later run recovered from the interrupted run; absent otherwise (FR-63) |

## How backup works

1. **Approval first.** Confirm with the user (or `-Force`) in step 0, before anything is installed or moved (FR-33).
   If approval is not given, nothing has changed and the run stops (exit 3).
2. **Record.** Write the manifest's file list (sizes, plus hashes for configuration) from the live locations.
3. **Move.** Move each live item into the backup folder. A move on the same drive is a rename. The files are not
   copied or deleted, and the live locations are left empty for a clean install.
4. **Verify.** Check every file in the manifest exists in the backup with the recorded size (and hash, for
   configuration). Set `status` to `verified`.
5. **If any step fails:** move whatever was already moved back to its live location, verify it, and stop with exit
   code 1. Nothing is deployed. If everything was moved back and verified, remove the backup folder when it holds
   only `manifest.json` and empty folders (ADR-028); otherwise keep it, and if moving back failed, stop with exit
   code 2 for manual recovery.

**Different drives:** if a live location is on a different drive from `%LOCALAPPDATA%` (possible when
`XDG_CONFIG_HOME` or `XDG_DATA_HOME` is set), a move would become copy-then-delete. When a backup is needed, the
bootstrapper checks this in step 0 for the live location of every item in the backup, including folders that do not
exist yet, because a rollback moves what the run created there into the backup. If any is on a different drive, it
stops before anything is installed or moved (exit 3), reporting why.

## How restore works (automatic rollback)

Triggered by a failure in steps 6–8 (ARCHITECTURE.md, On failure).

Before any step below, check that Neovim is closed (FR-34). If it is running, an interactive run asks the user to
close it and waits. If the user cancels, or the run is unattended (non-interactive, or `-Force`), stop with exit
code 2 before changing anything (ADR-025). The same check comes before reinstalling Neovim after a failure in
steps 2–5.

1. **Set aside the failed state.** Move whatever the failed run created in each live location into the backup's
   `failed\` folder, in a new folder named after the time of the restore.
2. **Copy back.** Copy each backed-up item to its live location. A copy, not a move, so the backup stays complete
   and can be used again.
3. **Verify** the restored files against the manifest.
4. **Neovim.** If the run changed the Neovim version, reinstall `previousNeovimVersion` via WinGet (FR-61). If
   WinGet cannot install the older version over the newer one, uninstall the newer Neovim and then install
   `previousNeovimVersion`. Before uninstalling, confirm WinGet still offers `previousNeovimVersion`; if it does not,
   do not uninstall, and stop with exit code 2. Uninstall only when WinGet or the installer refuses to replace the
   newer version; after any other failure, such as a failed download, keep the installed Neovim and stop with exit
   code 2. If no Neovim was installed before the run, the newly installed Neovim is left in place.
5. **Record** the outcome in the manifest (`status: restored`) and the run log.

A tree-sitter-cli that the run installed is not rolled back (ADR-034).

If any restore step fails, the run stops with **exit code 2**, prints the backup and log paths, and leaves both
untouched for manual recovery.

## Recovery from an interrupted run (FR-63)

A run that is stopped partway (Ctrl+C, power loss) cannot roll back. The next run recovers from it (ADR-032); the user
does not restore by hand or edit a manifest.

**Detection (step 0).** Look at the newest folder in `backups\`, leaving out folders whose name ends in `-recovery`.
Its run was interrupted if its manifest has neither `runCompleted` nor `resolvedAt`. This includes a run whose
rollback failed (exit code 2).

- Only folders named like a run (`<timestamp>`) count.
- A folder with no readable manifest and no backed-up files is from a run that stopped before it moved anything. It is
  skipped, and the next newest folder is checked.
- If the backup cannot be restored (files are missing or changed, or files are there but the manifest cannot be read),
  or a folder to move is on a different drive, the run stops with exit code 3, changes nothing, and says why.

**Approval (step 0).** Report the interrupted run and its backup path, and ask, or accept `-Force` (FR-33). Without
approval, stop with exit code 3 and change nothing. All other checks of step 0 come before the recovery starts,
including that Neovim is closed (FR-34) and that WinGet offers the versions to install. If it no
longer offers `previousNeovimVersion`, that does not stop the run (see step 2 below).

**Recovery (after step 0).**

1. **Keep the partial state.** Move what the interrupted run left in each live location into a new folder,
   `backups\<timestamp>-recovery`, with its own manifest. `<timestamp>` is the start of the current run.
2. **Restore** the interrupted run's backup as in "How restore works", steps 2-4: copy back, verify, and reinstall
   `previousNeovimVersion` if the installed version differs. Exception: if step 0 found that WinGet no longer offers
   that version, keep the installed Neovim, report it, and continue. Unlike a rollback, the run goes on to install the
   pinned version in step 2.
3. **Mark it resolved:** set `resolvedAt` and `status: restored` in the interrupted run's manifest. From then on it no
   longer counts as interrupted.
4. **Continue** with step 1 in the same run. That run makes its own backup before it replaces anything.

**Interrupted during the backup itself** (`status: created`): each item is moved in one step, so it is whole and in
one place. An item that is not in the backup folder was never moved: its live folder is the user's original, and both
steps 1 and 2 leave it where it is.

**Interrupted during the recovery:** the backup is not marked resolved, so the next run recovers again from the same
backup. The `-recovery` folder of the first attempt is kept and never restored from.

If a recovery step fails, the run stops with **exit code 2** and prints the paths of both folders and the log. Nothing
is deleted.

## Manual recovery

The next run recovers by itself from a run that ended with exit code 2 or was interrupted (see above). These steps are
for when that also fails, or to return to an earlier state at any time:

1. Close all Neovim instances.
2. Find the backup: the run log printed its path; otherwise use the newest folder in
   `%LOCALAPPDATA%\nvim-bootstrap\backups\`. Check `manifest.json` for the original locations.
3. Move the current contents of each original location into a new folder inside that backup (for example
   `manual-<date>\`). Do not delete them.
4. Copy `config\` back to the configuration location, and each folder under `data\` back to the matching place
   under the data location.
5. If `previousNeovimVersion` differs from the installed version, reinstall it:
   `winget install --id Neovim.Neovim --exact --version <previousNeovimVersion> --source winget`

   If a newer Neovim is installed, WinGet refuses this and reports that no available upgrade was found (see "Observed
   behavior: Neovim downgrade"). Then replace it, as automatic rollback does (ADR-028):

   1. Confirm that WinGet still offers the previous version:
      `winget show --id Neovim.Neovim --exact --version <previousNeovimVersion> --source winget`
      If it does not, uninstall nothing and keep the installed Neovim.
   2. Uninstall the newer Neovim: `winget uninstall --id Neovim.Neovim --exact`
   3. Run the `winget install` command above again.

   If the install fails for any other reason, such as a failed download, uninstall nothing; solve that problem and try
   again.
6. Start Neovim and confirm it loads.

The module's `Restore-ConfigurationBackup` function performs steps 3–4 for a given backup folder and supports
`-WhatIf`. It checks the backup first, and changes nothing if the backup is damaged or Neovim is running. The replaced
files go into the backup's `failed\` folder. From the folder of the release, in Windows PowerShell:

```powershell
Import-Module .\src\NeovimBootstrap.psd1
Restore-ConfigurationBackup -Path "$env:LOCALAPPDATA\nvim-bootstrap\backups\<timestamp>" -WhatIf   # preview
Restore-ConfigurationBackup -Path "$env:LOCALAPPDATA\nvim-bootstrap\backups\<timestamp>"
```

## Open questions

None.

## Observed behavior: Neovim downgrade

Tested in Windows Sandbox on 2026-12-29 (Windows 10.0.26100, WinGet v1.30.320), with Neovim 0.12.5 over 0.12.6:

- WinGet does not install an older Neovim over a newer one. `winget install` with the older version ends with exit code
  `0x8A15002B` ("No available upgrade found") and leaves the newer version in place. WinGet decides this itself, before
  it starts the Neovim installer, so the test does not show what the installer would do.
- Uninstalling the newer version and then installing the older one works. Automatic rollback and the recovery from an
  interrupted run both did this ("How restore works", step 4). An approved downgrade in step 2 does the same (ADR-036).
