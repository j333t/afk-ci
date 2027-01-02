# Changelog

## 0.1.2 · 2027-01-02

- A cancelled job no longer takes your screen: `keep-console.cs`, a small helper loaded into GitHub's runner, gives it back a hidden console right after a cancel. Why: the runner lets go of its console to cancel a step and never takes one back, so each later step opened a window or a Terminal tab ([actions/runner#4822](https://github.com/actions/runner/issues/4822)). It can go once GitHub fixes that.
- `check-windows.ps1` also cancels a step. `-Control` does the same without the helper, to prove the check would see a window. Why: the 0.1.1 check only covered starting.

## 0.1.1 · 2026-12-26

- Starting never takes your screen: the runner now runs in a hidden console, and logon starts it from a windowless shortcut instead of a `.cmd`. Why: both opened a visible console first, and Windows Terminal, when set to open new consoles in an existing window, put that in front as a tab.
- `resume` swaps an older logon `.cmd` for the shortcut by itself. Why: people who update shouldn't have to run setup again.
- `check-windows.ps1`: starts afk-ci both ways with a stand-in runner, and fails if a console window or a Terminal tab shows up.

## 0.1.0 · 2026-12-05 · first release

- `afk-ci` with status, auto, low, full, pause, stop, resume, setup, remove and help.
- Setup downloads GitHub's runner, registers it, starts it at logon and puts `afk-ci` on your PATH. It refuses public repos: a stranger's pull request would run on your machine.
- `stop` tells GitHub the killed job was cancelled. Why: otherwise GitHub thinks the runner is busy for over 10 minutes and holds the next job.
- The idle clock reads Windows' own tick count, and a reading of weeks counts as now. Why: a wrap-round once read as 49 days away, which would run jobs at full speed while you type.
- `check.ps1`: it parses, and the idle clock reads sanely, in both PowerShells.
