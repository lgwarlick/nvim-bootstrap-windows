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

| Scenario | What it shows |
|---|---|
| `WhatIf` | The harness works, and a `-WhatIf` run on a clean machine exits 0 and changes nothing |

## Results

Each run has its own folder, `TestResults\EndToEnd\<time>-<scenario>`, which Git ignores:

| File | Contents |
|---|---|
| `result.json` | Whether the scenario passed, the problems, the exit code, and the Windows and WinGet versions |
| `bootstrap.txt`, `bootstrap-errors.txt` | The output of the bootstrapper |
| `logs\` | The bootstrapper's run logs. A `-WhatIf` run writes none |
| `setup.log` | What happened in the sandbox before and after the scenario |
| `sandbox.wsb` | The Windows Sandbox configuration of the run |

## How it works

1. `Invoke-EndToEndTest.ps1` runs on the host. It downloads WinGet and creates the `.wsb` file, which needs full paths
   and is therefore not in the repository. The file maps the repository and the download read-only, and the result
   folder writable.
2. `Initialize-Sandbox.ps1` runs in the sandbox at logon. It installs WinGet, runs the scenario, and writes the
   results. It stops at once if it is not in Windows Sandbox.
3. `Scenarios\<name>.ps1` is the scenario. It gets `-RepositoryPath` and `-ResultPath`, runs the bootstrapper with
   `Invoke-Bootstrapper`, and returns an object with `ExitCode` and `Problems`; no problems means it passed.

The shared functions are in `EndToEnd.psm1`, with unit tests in `tests/Unit/EndToEnd.Tests.ps1`.
