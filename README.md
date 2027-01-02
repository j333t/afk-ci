# afk-ci

**Your laptop is your CI. It runs while you're away.**

afk-ci runs your GitHub Actions jobs on your own Windows machine, for free. It goes full speed once you've been away from the keyboard for 5 minutes, and drops to low priority the moment you're back, so your own work always comes first.

Made for anyone whose free GitHub Actions minutes ran out (private repos get 2,000 a month), or whose tests are too slow or too big for GitHub's machines.

```
> afk-ci
afk-ci (you/your-repo): ON, low speed, mode auto (you are at the keyboard).
  Now:     fix-login, running 3 min: Fix the login redirect
  Waiting: 1 job(s): add-reports
  Last:    main passed, 12 min ago: Merge pull request #41
```

## Set it up (about 3 minutes)

You need: Windows 10 or 11, the [GitHub CLI](https://cli.github.com) signed in (`gh auth login`), and admin rights on the repo.

1. **Put this folder somewhere without spaces in its path**, for example `C:\afk-ci`. Download the zip from the latest release (*Releases*, on the right of this page), or `git clone https://github.com/j333t/afk-ci C:\afk-ci`.
2. **In that folder, run:**
   ```
   afk-ci setup your-name/your-repo
   ```
   It downloads GitHub's own runner program, registers it with your repo, starts it now and at every logon, and puts `afk-ci` on your PATH.
3. **Send your jobs to it.** In your workflow file (`.github/workflows/*.yml`):
   ```yaml
   runs-on: [self-hosted, afk-ci]
   ```

That's it. Push a commit and watch `afk-ci`.

## The commands

| Type | What happens |
|---|---|
| `afk-ci` | What it's doing: on or off, speed and why, the job running now, what waits, the last result |
| `afk-ci auto` | The default. Full speed once you've been away, low while you're at the keyboard |
| `afk-ci low` | Low priority until you say otherwise |
| `afk-ci full` | Full speed until you say otherwise |
| `afk-ci pause` | Stop safely: waits for the running job to finish first |
| `afk-ci stop` | Stop at once: the running job fails |
| `afk-ci resume` | Start again, in auto |
| `afk-ci remove` | Unregister from GitHub and undo everything setup did |
| `afk-ci help` | This list |

While it's off, GitHub keeps new jobs waiting for up to 24 hours, and the runner picks them up when it starts again.

**Setup options:** `-Away 10` waits 10 minutes before going full speed (default 5) · `-Labels gpu,big` adds your own labels · `-NoStartup` doesn't start it at logon.

## How it works

- **Low and full are Windows process priority.** In low, the runner and everything a job starts (node, compilers, test databases) run *below normal*, so Windows gives your apps the CPU first. Jobs still run, just slower while you work.
- **Away means no keyboard or mouse input.** A small hidden loop checks every 20 seconds and switches the whole job's priority.
- **Stopping cleans up properly.** `stop` and `pause` end the job's whole process tree, including leftovers that outlive their parent (some test databases do).
- **Nothing takes your screen.** The runner works in a hidden console. A small helper (`keep-console.cs`, built on your machine at start) keeps it hidden after a cancelled job too, where GitHub's runner [would open windows](https://github.com/actions/runner/issues/4822).
- **Everything lives in this one folder:** GitHub's runner in `runner\`, your settings in `afk-ci.json`, the runner's log in `runner.log`.

## Private repos only

afk-ci refuses to set up on a public repo. On a public repo, anyone can open a pull request, and their code would run on your machine. [GitHub warns about the same thing.](https://docs.github.com/en/actions/reference/runners/self-hosted-runners) (`-AllowPublic` overrides this, if you know exactly why you need it.)

## Undo

`afk-ci remove`, then delete the folder. It unregisters the runner from GitHub, removes the logon start and takes the folder off your PATH.

## Limits

- Windows only, for now.
- One repo per folder. For a second repo, put a second copy in another folder and run setup there.
- A job's own memory use isn't limited; low priority shares the CPU, not RAM.

## Licence

MIT. Free to use, change and share.

Made by [Jeet Shah](https://github.com/j333t).
