# Decisions log

Judgment calls made while building Win10ExitReport, newest last within each section.
Format: **Decision** — why — consequence.

## Preflight: flagged facts (researched 2026-12-14)

### F1. Detecting consumer ESU enrollment without admin

**Finding.** Windows stores the consumer ESU state per user under
`HKCU\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows\ConsumerESU` in two DWORDs:
`ESUEligibility` (state) and `ESUEligibilityResult` (reason). Because it is HKCU, a standard
user can read it. Microsoft does **not** document these values; the mapping below comes from
the community ConsumerESU project script (abbodi1406/ConsumerESU, `Consumer_ESU_Enrollment.ps1`)
and Microsoft Q&A threads:

| ESUEligibility | Meaning | Report status |
|---|---|---|
| 0 | Unknown | Unknown |
| 1 | Ineligible | Not eligible |
| 2 | Eligible (not enrolled) | Eligible, not enrolled |
| 3 | DeviceEnrolled | Enrolled |
| 4 | ReEnrollReq | Needs re-enrolling |
| 5 | MSAEnrolled | Enrolled |
| 6 | ConsumerESUInactive | Not active |
| 7 | CommercialMigratedDevice | Not eligible (commercial) |
| 8 | LoginWithPrimaryAccountToEnroll | Sign in with the primary account to enroll |
| 9 | LoginWithPrimaryAccountToCompletePreOrder | Sign in with the primary account to finish |
| 10 | ComingSoon | Not offered yet |
| 11 | EEAFreeMSAEnrolled | Enrolled |
| 12 | EEAPaidMSAEnrolled | Enrolled |
| 13 | WarnInactiveMSA | Enrolled, but the Microsoft account must sign in soon |
| 14 | ReEnrollReqInactiveMSA | Needs re-enrolling |

`ESUEligibilityResult` 1 = SUCCESS; 2 = program not active; 3 = non-consumer device;
4 = commercial device; 5 = non-admin; 6 = child account; 7 = embargoed region; 8 = Azure
(Entra) device; 11 = feature disabled; 12 = key-based ESU; 100+ = check failed.

**Design.** `Get-W10EsuCheck` reads only these two values (no executable, no writes, no
`ClipESUConsumer.exe`, no feature overrides). Any value not in the table, a missing key, or a
read error is reported as **"Unknown — check Settings > Update & Security > Windows Update"**,
so the script keeps working if the mapping is wrong or Microsoft changes it. The verdict never
depends on ESU state alone: it only changes wording (e.g. "already enrolled").

**Not done.** Key-based (commercial) ESU via `SoftwareLicensingProduct` was skipped: it is for
organizations, the WMI query is slow (often 10 s+), and the spec only asks about consumer ESU.

**Only the user can test.** Real values on an enrolled and a not-enrolled PC → HUMAN-STEPS.

### F1b. Consumer ESU end date (not flagged, but verdict-critical)

**Finding.** Microsoft extended consumer ESU by one year to **October 12, 2027** (originally
October 13, 2026); enrolled devices roll over automatically. Reported by BleepingComputer,
TechRepublic and Tom's Hardware (Oct 2026) from an edit to Microsoft's ESU support page.
Commercial ESU year 3 ends October 10, 2028.

**Design.** Dates live in `data/lifecycle.json`, not in code, with built-in defaults if the
file is missing. If Microsoft moves the date again, edit one JSON value.

### F2. Source of Microsoft's Windows 11 supported-processor lists

**Finding.** Microsoft Learn, one page per vendor per Windows version:

- `https://learn.microsoft.com/en-us/windows-hardware/design/minimum/supported/windows-11-25h2-supported-intel-processors`
- `.../windows-11-25h2-supported-amd-processors`
- `.../windows-11-25h2-supported-qualcomm-processors`

24H2 pages exist with the same layout; a 26H1 page exists for new Arm devices only; no 26H2
page was found (26H2 keeps 25H2's requirements). **Important format change:** since 24H2 the
tables are **series-level**, not model-level. Columns are `Manufacturer | Product Name |
Series` (AMD adds `Exception`), e.g. `Intel | Intel® Core™ | 8th Generation Core i7 Processors`,
`AMD | Ryzen™ | 3000 Series | G & GE`, `Qualcomm® | Snapdragon™ X Elite | X1E`. The older
21H2–23H2 pages used `Manufacturer | Brand | Model` per model. Microsoft also states that
newer generations following the same principles count as supported even if not yet listed.

**Design.**
- `tools/Update-CpuList.ps1` fetches the pages (URL pattern by `-Version`, default `25H2`),
  parses every `<table>` by header names, and accepts **both** formats. Output is
  `data/win11-cpus.csv` with `# as_of:`, `# source:` and `# sample:` header lines.
- The matcher understands series rules (Intel "Nth Generation Core iX", "Core Ultra
  (Series N)", "Xeon Scalable", `G4000`/`W-2400`-style series with zeros as wildcards,
  AMD exceptions like "G & GE", Qualcomm series prefixes) and exact old-style models.
- A CPU newer than anything listed in its family (e.g. Core gen 15 when the list stops at 14)
  is reported **"likely supported"** (amber), never red, because of Microsoft's statement.
- The repo ships only a small **fake** `data/win11-cpus.csv` marked `# sample: true`. With a
  sample list the CPU check reports **"Unknown — CPU list not loaded"** (grey) instead of
  guessing. HUMAN-STEPS tells the user to run the refresh.

### F3. Which checks need elevation on Windows 10

| Check | Non-admin? | Source / note |
|---|---|---|
| `Confirm-SecureBootUEFI` | **No.** Errors with "Unable to set proper privileges. Access was denied." | Microsoft cmdlet docs |
| `Get-Tpm` / `Win32_Tpm` (`root\CIMV2\Security\MicrosoftTpm`) | **No** | Vendor guides (Dell, NinjaOne). Microsoft does not state it, so treat as admin-only. |
| `Win32_EncryptableVolume` (`root\CIMV2\Security\MicrosoftVolumeEncryption`) | **No.** WBEM_E_ACCESS_DENIED 0x80041003 | Microsoft Q&A |
| `manage-bde -status` | **No** | admin-only tool |
| Shell property `System.Volume.BitLockerProtection` | **Yes** | undocumented. Values found empirically: 1 on, 2 off, 3 encrypting, 4 decrypting, 5 suspended, 6 on (locked), 8 waiting for activation. Can return null. |
| BitLocker on Home | Not available. Home has no BitLocker management, but "Device encryption" (BitLocker underneath) may be on. The shell property still reports it. | |
| `MSFT_MpComputerStatus` (Defender) | No authoritative answer | Try it, fall back to `root\SecurityCenter2`, else "couldn't read" |

**Design.**
- TPM 2.0 and Secure Boot run **only when elevated**, as the spec says. Otherwise they report
  **"Needs admin to check"** (grey) and never call the APIs.
- BitLocker uses `Win32_EncryptableVolume` when elevated and the shell property otherwise.
  Unknown values or null → "Couldn't read".
- Every check catches its own errors and degrades to grey "Couldn't check", so one failure
  never stops the report.

**Only the user can test.** An elevated run on a real PC → HUMAN-STEPS.

**Verified in the M3 smoke run** (real Windows 10 22H2 Pro PC, not elevated):
`MSFT_MpComputerStatus` (Defender) **is** readable without admin. The BitLocker shell property
returned a value without admin. The HKCU `ConsumerESU` values were readable and showed an
enrolled state (3 / 1), which confirms F1's mapping for "enrolled".

## Build decisions

- **D1. Repo hygiene.** `PROMPT.md` and the whole `.claude/` folder are git-ignored. They are
  the author's agent instructions and harness settings, not part of the product, and they
  mention local drive letters and personal tooling. `.claude/settings.local.json` is also
  listed explicitly, as the spec requires. The user can un-ignore them before publishing.
- **D2. Commit attribution.** Commits carry the standard `Co-Authored-By: Claude …
  <noreply@anthropic.com>` trailer. That is a public no-reply bot address, not personal data.
  Strip it before PUBLISH if it is unwanted.
- **D3. Only `powershell.exe` via Bash.** Tests run only with the exact `Invoke-Pester` command
  and the smoke test only with the exact `-File` command. A syntax/parse check of every `.ps1`
  is a Pester test, so no extra PowerShell invocations are needed.
- **D3b. Pester version.** This PC has Pester **6.3.0** (the spec said 5; 6 is a superset for
  this use). Tests use only Pester 5-compatible syntax and assert major version >= 5.
- **D5. Thresholds** (plain-English traffic lights, not Microsoft rules except where noted):
  - RAM: < 4 GB red (Microsoft minimum); 4–8 GB amber ("meets the minimum"); 8 GB+ green.
    When module sizes are unreadable, the reported total is used and 3.5 GB counts as 4 GB,
    because firmware reserves part of the memory.
  - System drive: < 64 GB total fails Windows 11 (Microsoft minimum). Free space < 10 GB red,
    < 25 GB amber (in-place upgrades need roughly 20–25 GB), otherwise green.
  - Last update: ≤ 45 days green, ≤ 90 amber, older red. Defender definitions > 7 days amber.
- **D6. Fixable vs. failing.** These count as **fixable** blockers, not "replace": a TPM
  that is missing or switched off (CPUs on the list have firmware TPM 2.0, usually just
  turned off), Secure Boot off, legacy BIOS mode (needs MBR2GPT and a firmware switch, so
  "ask a technician"), a 32-bit OS on a 64-bit CPU (clean install), and low free space.
  TPM 1.2, an unlisted or excluded CPU, < 4 GB RAM and a < 64 GB drive are **fail**.
- **D7. Restart pending** also counts `PendingFileRenameOperations`. Only its presence is used,
  never its contents (which are file paths).
- **D9. Two smoke tests.** The spec asks for a Pester smoke test *and* for the manual smoke
  command to be run exactly as written. Both exist. `tests/Smoke.Tests.ps1` starts a child
  `powershell.exe -File Win10ExitReport.ps1 -OutputPath <TestDrive>` with a 3-minute timeout and
  kills it on overrun. The manual command is run separately with `-OutputPath` set to a new
  `mktemp -d` folder, then the folder is deleted.
- **D10. Report output.** HTML is plain ASCII (all non-ASCII text is HTML-encoded, symbols are
  entities). It has no scripts, no external CSS, fonts or images, colors that work in light and
  dark mode, and a text label next to every color dot. With no `-OutputPath`, reports go to
  `reports\` next to the script (git-ignored; handy on a USB stick) or to the temp folder if that is
  read-only. File names hold only a timestamp, never the computer name.
- **D15. CPU refresh safety.** `tools/Update-CpuList.ps1` downloads HTML only (TLS 1.2,
  `-UseBasicParsing`). It refuses to write fewer than `-MinRows` (default 40; the real 25H2 lists
  total about 128 rows) and checks that the new file loads and compiles with the main script's
  matcher before copying it over the old one. It supports `-WhatIf`. Rows in a naming pattern the
  matcher does not know are reported as a warning, not silently dropped. Tests mock the download
  and never touch the network; the user runs the real refresh (HUMAN-STEPS).
- **D17. Sample reports.**
  - `tools/New-SampleReport.ps1` shadows every system-reading command (CIM, registry, COM,
    Secure Boot, elevation) with functions that return made-up values. The real check, verdict
    and report code then runs unchanged.
  - It produces two samples, an ESU path and an upgrade-with-fixes path, so the README can show
    both.
  - The timestamp is fixed and has a `+00:00` offset, so samples are reproducible and reveal no
    time zone.
  - Under D3, only the prescribed commands run PowerShell. So the generator runs inside a test
    (`tests/Docs.Tests.ps1`, in a background job), and its output is compared with `docs/`
    ("approved files").
  - On a mismatch, the new files are left in `%TEMP%\Win10ExitReport-received-samples` for
    review. That is how `docs/` was first populated; the folder was then deleted.
  - The samples use the realistic test fixture CPU list, not `data/`, so they do not change
    when the shipped list is refreshed.
- **D18. Stretch S1.** `Run-Win10ExitReport.cmd` calls Windows PowerShell by its full path with
  `-ExecutionPolicy Bypass` (this process only, no setting changed) and the new `-Open` switch,
  then pauses so the window stays readable. `-Open` failing (no browser) is not an error.
- **D19. Tests survive the CPU refresh.**
  - Tests that needed the fake sample now use `tests/fixtures/win11-cpus.sample.csv`, not
    `data/`.
  - The shipped-file test accepts either the marked sample or a dated real snapshot in which at
    least 90% of rows compile. That keeps the suite green after HUMAN-STEP 1 and still flags a
    Microsoft naming change.
- **D8. Pester 6 mocks.** On Pester 6, a call that matches no parameter filter throws instead of
  running the real command. Tests add explicit defaults: a pass-through for `Test-Path`, and
  "throw" for CIM and registry reads, so no test ever reads the real system by accident.
- **D20. Microsoft's pages are decoded as UTF-8.**
  - In Windows PowerShell 5.1, `Invoke-WebRequest` reads a page as ISO-8859-1 when the server's
    Content-Type names no charset. In the first real refresh, that turned every trademark sign
    into three junk characters.
  - `Get-W10WebText` now decodes the raw bytes itself: the charset the server names, otherwise
    UTF-8.
  - The update refuses to write text that still looks garbled, and a test checks the shipped
    file.
- **D21. Click-only scope.**
  - After trying it, the owner wants the tool to be one thing: double-click, get the answer.
  - The weekly self-check mode, its e-mail summary and credential lookup, and the per-user
    install/uninstall scripts with their logon task were removed, along with their tests.
  - The script now has four parameters: `-OutputPath`, `-Open`, `-CpuListPath` and
    `-LifecyclePath`. A test pins that list. It exits 0 on success and 1 on error.
  - Gaps in the D and M numbering are the removed items.
