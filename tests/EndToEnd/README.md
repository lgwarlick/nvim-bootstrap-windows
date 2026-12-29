# End-to-end tests

These tests run the bootstrapper for real, with WinGet and Neovim, in Windows Sandbox
([ADR-021](../../docs/DECISIONS.md#adr-021-windows-sandbox-for-end-to-end-tests)). Each run starts from a clean
Windows 11, and closing the sandbox discards it. Nothing is installed on this machine.

## Before the first run

- Windows Sandbox must be enabled (optional feature `Containers-DisposableClientVM`). This changes the machine, so it
  needs the project owner's approval.
- The first run downloads WinGet (about 320 MB), because Windows Sandbox has none. The version and hashes are in
  `WinGet.psd1`.

## Run a scenario

In Windows PowerShell 5.1, from the repository root. Close any open sandbox first; only one can be open.

```powershell
tests\EndToEnd\Invoke-EndToEndTest.ps1 -Scenario WhatIf            # run it and show the result
tests\EndToEnd\Invoke-EndToEndTest.ps1 -Scenario WhatIf -KeepOpen  # leave the sandbox open afterwards
tests\EndToEnd\Invoke-EndToEndTest.ps1 -Scenario WhatIf -WhatIf    # only say what would be done
```

The sandbox opens in a window, works without input, and shuts down when the scenario ends. Exit codes: 0 the scenario
passed, 1 it failed, 2 it could not run or gave no result in time.

A scenario that installs takes about 10 to 15 minutes on the reference test device. `-TimeoutMinutes` sets how long to
wait (120 by default).

| Scenario | What it shows |
|---|---|
| `WhatIf` | The harness works, and a `-WhatIf` run on a clean machine exits 0 and changes nothing |
| `FreshInstall` | A clean machine gets every program for the whole machine, the configuration, and the plugin data; a rerun changes nothing |
| `ExistingConfiguration` | Without approval, a run exits 3 and changes nothing; with `-Force`, the user's files are backed up and the release is installed |
| `Upgrade` | The current release replaces an earlier one that was really installed (`tests/Fixtures/PreviousRelease.psd1`); a rerun changes nothing |
| `Rollback` | A run that fails after it replaced Neovim puts the earlier release back and exits 1; a rollback that fails exits 2, and the next run recovers. `5-winget-downgrade.txt` records what WinGet does with an older Neovim |
| `Downgrade` | With a newer Neovim installed, a run exits 3 without `-AllowNeovimDowngrade`, also with `-Force`; with it, the newer Neovim is uninstalled and the release installed; a rerun changes nothing |
| `InterruptedRun` | After a run was killed between the backup and the deployment, the next one exits 3 without approval, and recovers and finishes with `-Force` |
| `Unelevated` | After an elevated install, a Neovim without administrator rights loads the configuration, and the user may write every plugin, Mason, and parser file. `2-unelevated.json` has the evidence |

## Results

Each run has its own folder, `TestResults\EndToEnd\<time>-<scenario>`, which Git ignores:

| File | Contents |
|---|---|
| `result.json` | Whether the scenario passed, the problems, the exit code, the Windows and WinGet versions, and the state of Smart App Control before it was turned off |
| `<run>.txt`, `<run>-errors.txt` | The output of each run of the bootstrapper, such as `1-install.txt` |
| `logs\` | The bootstrapper's run logs. A `-WhatIf` run writes none |
| `setup.log` | What happened in the sandbox before and after the scenario |
| `sandbox.wsb` | The Windows Sandbox configuration of the run |

## How it works

1. `Invoke-EndToEndTest.ps1` runs on the host. It downloads WinGet and creates the `.wsb` file, which needs full paths
   and is therefore not in the repository. The file maps the repository and the download read-only, and the result
   folder writable. It keeps this machine awake until the scenario ends, because standby pauses the sandbox.
2. `Initialize-Sandbox.ps1` runs in the sandbox at logon. It turns Smart App Control off there, because it can block Git
   and then an install never ends (#195), and installs WinGet. Then it runs the scenario and
   writes the results. It stops at once if it is not in Windows Sandbox.
3. `Scenarios\<name>.ps1` is the scenario. It gets `-RepositoryPath` and `-ResultPath`, runs the bootstrapper with
   `Invoke-Bootstrapper`, and returns an object with `ExitCode` and `Problems`; no problems means it passed.

Everything in Windows Sandbox is elevated, because UAC is off there; a scheduled task with limited rights is elevated too.
The scenario `Unelevated` therefore starts its check, `Test-UnelevatedNeovim.ps1`, with `runas.exe /trustlevel`, which
denies the administrator rights, and lowers the integrity level to medium. Neovim itself reports its rights.

The shared functions are in `EndToEnd.psm1`, with unit tests in `tests/Unit/EndToEnd.Tests.ps1`.
