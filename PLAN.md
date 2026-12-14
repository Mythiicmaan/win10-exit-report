# Plan

Build one milestone at a time; commit when its tests pass. MVP = M0–M7. Stretch only after
every MVP test passes. Test command (the only one used):
`powershell.exe -NoProfile -ExecutionPolicy Bypass -Command Invoke-Pester -Path ./tests -Output Detailed`

## M0 — Scaffold
- `PLAN.md`, `DECISIONS.md` (preflight findings), `.gitignore`, `tests/Repo.Tests.ps1`.
- **Accept:** Pester 5 loads; `.gitignore` covers reports, logs, exports, `.env`, config,
  personal files, `.claude/settings.local.json`; every `.ps1` in the repo parses with no errors;
  a privacy scan of tracked text files finds no personal emails, user-profile paths, private
  or tailnet IPs, or tailnet host names.

## M1 — Checks (data collection)
- `Win10ExitReport.ps1` (PowerShell 5.1, no modules) with one function per check: OS
  (edition/build/22H2/64-bit/domain), CPU vs snapshot, RAM, system disk, last update, pending
  reboot, Defender, BitLocker, TPM, Secure Boot, consumer ESU state. Loaders for
  `data/win11-cpus.csv` and `data/lifecycle.json`. The CPU matcher handles series and model formats.
- Script is dot-source safe (no side effects when dot-sourced).
- **Accept:** a Pester test with mocked CIM/registry data for every check, covering green /
  amber / red / grey paths. TPM and Secure Boot never touch their APIs when not elevated.
  Collected data never contains names, serials or MACs, even when the mocks supply them.

## M2 — Verdict
- `Get-W10Verdict`: Upgrade / Upgrade (likely, confirm) / ESU / Replace / Already Windows 11,
  plus reasons and ordered plain-English next steps.
- **Accept:** scenario tests for each verdict, including ESU after its end date, non-consumer
  editions, domain-joined PCs, unknown CPU list, not elevated, and an already-enrolled PC.

## M3 — Output and smoke test
- Report object → JSON + self-contained HTML (inline CSS, traffic lights with text labels, no
  external resources, all text HTML-encoded) written to `-OutputPath` (created if missing).
- **Accept:** rendering tests (encoding, required sections, no `<script src`/`http` resources).
  A Pester smoke test runs the real script non-elevated in a child `powershell.exe` with a
  timeout, validates HTML and JSON, checks they contain no username or computer name, and kills
  the process on timeout. The manual smoke command passes and its temp dir is deleted.

## M5 — CPU list refresh tool
- `tools/Update-CpuList.ps1`: fetch (TLS 1.2), parse both table formats, and write CSV with
  `as_of`/`source`/`sample: false` headers. `-WhatIf` supported.
- **Accept:** parser tests on fake HTML fixtures (series + legacy format, entities, links,
  symbols) and an end-to-end test with web requests mocked. The output round-trips through the
  main script's loader.

## M7 — Docs and samples
- `README.md`: portfolio summary first (what, why, how tested, sample report), then: how to
  run it, troubleshooting, client privacy statement, HUMAN-STEPS.
- `docs/sample-report.html` + `.json` generated from fake data by `tools/New-SampleReport.ps1`.
- **Accept:** full test run green; repo privacy scan green; samples contain only fake data.

## Stretch (only if all MVP tests pass)
- S1: `Run-Win10ExitReport.cmd` double-click launcher for USB use. Done, with `-Open`.

## Status
Done and committed; the full test run is green. Items that need the owner (CPU refresh,
elevated run, a run on another PC, publishing) are in README.md > HUMAN-STEPS.

**Scope change (2026-12-14).** The owner narrowed the tool to click-and-report. M4 (weekly
self-check and e-mail), M6 (install/uninstall and logon task) and stretch S2 (change notes
between self-checks) were built, then removed. See DECISIONS D21.
