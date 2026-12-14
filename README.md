# Win10ExitReport

Read-only PowerShell 5.1 script that tells you whether a Windows 10 PC should upgrade to Windows 11, enroll in Extended Security Updates, or be replaced.

## At a glance

**What it does.** It checks one PC: Windows edition and version, processor, memory, disk,
TPM, Secure Boot, Extended Security Updates (ESU) enrollment, Windows Update, pending restart,
antivirus and BitLocker. It then writes a plain-English HTML report with traffic lights and
numbered next steps, plus a JSON file with the same data. The recommendation is one of:

- **Upgrade** to Windows 11 (free), after fixing anything fixable such as Secure Boot or disk space.
- **Enroll in ESU**, which keeps Windows 10 patched until October 12, 2027, and plan a replacement.
- **Replace** the PC.

**Why.** Windows 10 support ended on October 14, 2025. Many people (family, friends, small
offices) don't know which of the three paths applies to their PC, and the answer depends on
details that are tedious to look up by hand. Double-click the launcher and it answers in about a
minute, from a USB stick, without installing anything, without admin rights, and without
collecting personal data.

**How it is tested.**
- About 270 Pester tests. Every check runs against mocked CIM and registry data, and a
  catch-all mock makes any unexpected real system read fail the test.
- A scenario matrix covers the recommendation logic.
- A smoke test runs the real script non-elevated in a child process with a timeout, then
  validates the HTML and JSON it writes.
- Privacy tests scan every publishable file and the smoke-test output for user names, computer
  names, profile paths, private IPs and e-mail addresses.
- The CPU-list refresh tool is tested with every network call mocked.

**Sample report (fake data).** These are made-up PCs, built by
[`tools/New-SampleReport.ps1`](tools/New-SampleReport.ps1):

- [docs/sample-report.html](docs/sample-report.html): ESU path. Download it and open it in a browser.
- [docs/sample-report-upgrade.html](docs/sample-report-upgrade.html): upgrade path with fixable items.
- Each has a JSON twin alongside it.

The first sample in short (lights, check names and steps as in the report; summaries shortened):

```text
Recommendation: Enroll in Extended Security Updates, then plan to replace by October 12, 2027

  [OK       ] Windows version                   Windows 10 Home 22H2 (build 19045.6691)
  [Problem  ] Processor (CPU)                   Core i5-7500 is not on Microsoft's supported list
  [OK       ] Memory (RAM)                      8 GB installed
  [OK       ] System disk                       41 GB free on C:
  [OK       ] TPM security chip                 TPM 2.0 is present and on
  [OK       ] Secure Boot                       UEFI mode, Secure Boot on
  [Attention] Extended Security Updates (ESU)   Eligible but not enrolled
  [OK       ] Windows Update                    Last update 24 days ago
  [OK       ] Pending restart                   No restart is waiting
  [OK       ] Antivirus                         Microsoft Defender real-time protection is on
  [Info     ] Drive encryption (BitLocker)      Not part of Windows 10 Home

Next steps
  1. Enroll: Settings > Update & Security > Windows Update > "Enroll now" ...
  2. Before buying anything, double-check with Microsoft's PC Health Check app ...
  3. Plan and budget for a replacement PC before October 12, 2027 ...
  4. Back up your personal files ...
```

## Contents

- [Requirements](#requirements)
- [How to run it](#how-to-run-it)
- [Troubleshooting](#troubleshooting)
- [Privacy statement](#privacy-statement)
- [How the recommendation is made](#how-the-recommendation-is-made)
- [Development](#development)
- [HUMAN-STEPS](#human-steps)
- [License](#license)

## Requirements

- Windows 10 (on Windows 11 it simply says so) with the built-in Windows PowerShell 5.1.
- No modules, downloads or admin rights. Admin is optional and adds the TPM and Secure Boot checks.
- For development only: Pester 5 or later.

## How to run it

1. On the PC to check, you need these three items in one folder: a USB stick, any folder, or
   this repository as it is:
   - `Win10ExitReport.ps1`
   - `Run-Win10ExitReport.cmd`
   - the `data` folder
2. Double-click **`Run-Win10ExitReport.cmd`**. A window shows the recommendation and the list
   of checks, and the full report opens in the browser. Press any key to close the window.
3. The report (HTML and JSON) is also saved in a `reports` folder next to the script.

Nothing is installed and nothing keeps running. To remove every trace, delete the folder, or
just its `reports` folder.

Or from a PowerShell window in that folder:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Win10ExitReport.ps1
```

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Win10ExitReport.ps1 -OutputPath D:\Reports -Open
```

- `-OutputPath` picks the folder for the two files (`Win10ExitReport-<date>-<time>.html/.json`).
  Without it, the files go to `reports\` next to the script. If that folder is read-only, they go
  to `%TEMP%\Win10ExitReport`.
- **Optional, for the full picture:** run it from an administrator PowerShell window
  (Start menu > type *PowerShell* > *Run as administrator*). TPM and Secure Boot are then
  checked instead of showing "Needs admin to check", and BitLocker is read through WMI.
- The script only reads. It never changes settings, installs anything or contacts the network.

## Troubleshooting

| Symptom | Fix |
|---|---|
| "running scripts is disabled on this system" | Use the `.cmd` launcher or the `powershell.exe -ExecutionPolicy Bypass -File ...` command above. This applies to that one run only and changes no setting. |
| Downloaded ZIP: Windows warns about the files | Right-click the ZIP > Properties > **Unblock** before extracting. |
| TPM / Secure Boot show "Needs admin to check" | Expected without admin. Run from an administrator PowerShell window for those two checks. |
| CPU shows "sample data" (grey) | The CPU list in `data\` is marked `# sample: true` (test data). Copy the real file from the repository, or run `tools\Update-CpuList.ps1` (see HUMAN-STEPS). |
| CPU says "not listed", but the PC is fairly new | The list is a dated snapshot. Refresh it, and confirm with Microsoft's PC Health Check app, which has the final word. |
| ESU says "has not offered ESU enrollment yet" or "Couldn't tell whether this PC is enrolled" | Windows records ESU status only after the ESU feature has reached the PC. Install all updates, restart, then look in Settings > Update & Security > Windows Update. |
| "Cannot write to the output folder" | The USB stick is read-only or full. Use `-OutputPath` with a writable folder. |
| Antivirus flags the script | It is plain text you can read. Nothing is downloaded or run besides Windows' own PowerShell. |

## Privacy statement

*For people whose PC is checked with this tool:*

- **What is collected:**
  - Windows edition, version and build
  - processor model
  - total memory
  - system-drive size and free space
  - date of the last installed update
  - whether a restart is pending
  - antivirus on/off
  - BitLocker on/off
  - TPM and Secure Boot state
  - whether the PC is enrolled in Extended Security Updates
- **What is never collected:**
  - user names, account names or e-mail addresses
  - the computer name
  - file or folder names
  - serial numbers, product keys or hardware IDs
  - MAC or IP addresses
  - browser data or documents

  Error messages are scrubbed of the user name, computer name and profile path before they
  are saved.
- **Where it goes:** two files (HTML and JSON) in the folder you choose, by default next to the
  script. Nothing is sent anywhere. The script makes no network connections.
- **What is changed on the PC:** nothing. Every check only reads, and nothing is installed or
  left running.
- **Removing it:** delete the two report files.

## How the recommendation is made

- **Hardware** (CPU, RAM, disk, TPM, Secure Boot, 64-bit) is graded for Windows 11 as Pass,
  Fixable, Fail or Unknown:
  - The CPU is compared with a dated snapshot of Microsoft's supported-processor lists in
    `data\win11-cpus.csv`.
  - "Fixable" covers things like Secure Boot off, a TPM that is turned off in firmware, or low
    free space.
  - A disk under 64 GB, less than 4 GB of RAM, or a CPU missing from the list is a Fail.
- **All Pass or Fixable:** **Upgrade**, with the fixes listed as next steps.
- **Something Unknown, nothing failing** (for example, TPM not checked without admin):
  **Probably ready for Windows 11: confirm first**, with a PC Health Check step and the ESU
  fallback.
- **Any Fail:**
  - **ESU** if it is still available for this PC (consumer edition, before October 12, 2027,
    not managed by an organization).
  - **Replace** otherwise.
- **ESU enrollment** is read from per-user Windows values (no admin needed). Microsoft does not
  document these values, so this is a best-effort reading: when in doubt the report says
  "Couldn't tell" and points to Settings.
- **Maintenance steps** (restart pending, old updates, antivirus off, BitLocker recovery key)
  are added to whichever path applies.

Dates live in [`data/lifecycle.json`](data/lifecycle.json). The research behind each rule is in
[DECISIONS.md](DECISIONS.md).

## Development

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command Invoke-Pester -Path ./tests -Output Detailed
```

| Path | What |
|---|---|
| `Win10ExitReport.ps1` | The whole tool: checks, verdict, HTML/JSON report |
| `Run-Win10ExitReport.cmd` | Double-click launcher |
| `data/` | CPU snapshot (Microsoft's Windows 11 25H2 lists, dated in the file header) and lifecycle dates |
| `tools/Update-CpuList.ps1` | Rebuilds the CPU snapshot from Microsoft Learn (`-WhatIf` supported) |
| `tools/New-SampleReport.ps1` | Rebuilds `docs/sample-report*` from made-up PCs |
| `tests/` | Pester tests and fixtures (fake data only) |
| `PLAN.md`, `DECISIONS.md` | Milestones with acceptance criteria; research notes and judgment calls |

Reports are git-ignored, so a run from the repository folder never adds them to git.

## HUMAN-STEPS

Things only the owner can do. Work through them in order.

- [ ] **1. Refresh the CPU list.** The repo ships a dated snapshot (`# as_of:` at the top of
  `data/win11-cpus.csv`). Refresh it when Microsoft publishes a new Windows 11 version (add
  `-Version 26H2`, for example), or when a recent CPU shows as not listed. From the repo folder:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Update-CpuList.ps1 -WhatIf
  ```

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\Update-CpuList.ps1
  ```

  It should print three lines (intel, amd, qualcomm) with row counts and "Saved ...". If it
  warns about rows it doesn't understand, note them. Then run the tests (command under
  Development); the snapshot test checks the new file. Commit `data/win11-cpus.csv`.
- [ ] **2. Elevated run.** Open PowerShell **as administrator**, `cd` to the repo folder and run:

  ```powershell
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Win10ExitReport.ps1 -OutputPath $env:TEMP\w10er-admin
  ```

  Check that:
  - TPM and Secure Boot now show a real result instead of "Needs admin to check".
  - In the JSON, `checks` > `bitlocker` > `data.Method` is `WMI`, and the state matches
    Control Panel > BitLocker.

  To look at the HTML, open it from File Explorer rather than the admin window, so the browser
  does not run as administrator. Then delete `%TEMP%\w10er-admin`.
- [ ] **3. Run on someone else's PC.** Copy the three items listed under "How to run it" to a
  USB stick. Double-click the launcher on that PC as a normal user. Check that the report opens
  and is saved on the stick. If that PC is **not enrolled in ESU**, check that the ESU row says
  "Eligible but not enrolled" (or explains why not) and matches Settings > Windows Update.
- [ ] **4. Before publishing.**
  1. Check that the commit author name and e-mail are fine to make public:

     ```powershell
     git log --format='%an %ae' | Sort-Object -Unique
     ```

     If GitHub's "Block command line pushes that expose my email" is on and this is a private
     address, the push will be rejected.
  2. The license is MIT (`LICENSE`). Change it before publishing if you want a different one.
  3. `PROMPT.md` and `.claude/` are git-ignored and stay private.
  4. Reply **PUBLISH** when ready.

## License

MIT. See [LICENSE](LICENSE).
