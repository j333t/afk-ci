// Keeps a cancelled job off your screen. GitHub's runner lets go of its hidden console to cancel a step and never takes
// one back, so every later step opens a console of its own, on screen: https://github.com/actions/runner/issues/4822
// Here the job's process (Runner.Worker) gets a hidden console again the moment it has none. afk-ci builds this file when it
// starts the runner, and .NET loads it through DOTNET_STARTUP_HOOKS. Delete it, and its lines in afk-ci.ps1, once GitHub fixes the issue.
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class StartupHook
{
    [DllImport("kernel32.dll")] static extern uint GetConsoleCP();   // 0: no console
    [DllImport("kernel32.dll")] static extern bool AttachConsole(uint pid);

    public static void Initialize()
    {
        try
        {
            if (!string.Equals(Process.GetCurrentProcess().ProcessName, "Runner.Worker", StringComparison.OrdinalIgnoreCase)) return;
            Environment.SetEnvironmentVariable("DOTNET_STARTUP_HOOKS", null);   // the job's own .NET programs don't need it
            Keep();
        }
        catch { }   // never the reason a job fails
    }

    public static void Keep()
    {
        var t = new Thread(Watch);
        t.IsBackground = true;
        t.Priority = ThreadPriority.Highest;   // it has a few ms before the next step starts
        t.Start();
    }

    static void Watch()
    {
        Process spare = null;
        while (true)
        {
            try
            {
                if (spare == null || spare.HasExited) spare = Spare();
                if (Gone())
                {
                    // the old spare may go: a console lives as long as anyone is on it
                    if (AttachConsole((uint)spare.Id)) { spare.Kill(); spare = null; }
                }
            }
            catch { Thread.Sleep(1000); }
            Thread.Sleep(1);
        }
    }

    // the runner is also without a console for a moment on its way to the step it cancels: joining one then would stop the cancel
    static bool Gone()
    {
        if (GetConsoleCP() != 0) return false;
        var w = Stopwatch.StartNew();
        while (w.ElapsedMilliseconds < 3) { if (GetConsoleCP() != 0) return false; Thread.Sleep(0); }
        return true;
    }

    // a program that only waits, on a hidden console of its own. Not the listener's console: the next Ctrl+C would stop the runner.
    // It ends by itself with the job, when its input closes.
    static Process Spare()
    {
        var i = new ProcessStartInfo(Environment.SystemDirectory + "\\findstr.exe", "x");
        i.UseShellExecute = false; i.CreateNoWindow = true; i.RedirectStandardInput = true; i.RedirectStandardOutput = true;
        return Process.Start(i);
    }
}
