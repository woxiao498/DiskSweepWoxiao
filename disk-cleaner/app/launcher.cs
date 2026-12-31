using System;
using System.Collections.Generic;
using System.Security.Cryptography;
using System.IO;
using System.Reflection;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Windows.Forms;

[assembly: AssemblyTitle("净界 DiskSweep")]
[assembly: AssemblyProduct("净界 DiskSweep")]
[assembly: AssemblyDescription("净界 · 本地磁盘清理工具")]
[assembly: AssemblyCompany("woxiao498")]
[assembly: AssemblyVersion("2.0.2.0")]
[assembly: AssemblyFileVersion("2.0.2.0")]
[assembly: AssemblyInformationalVersion("2.0.2")]

internal static class DiskSweepLauncher
{
    // Pin the reviewed engine and browser code for this release. Ignore mutable logs and backups.
    private static readonly Dictionary<string,string> Files = new Dictionary<string,string>
    {
        { @"app\engine\core.cs", "wnax0rhlrqyRtMgO5HV0m7nQeuW9ekIVSZgRsU7qd1Y=" },
        { @"app\engine\dedup.cs", "CDS8dOv/hzqTlxJXKudlvOg4yv3BIIgnFPEsynrQp4s=" },
        { @"app\engine\memory.ps1", "6fK3ZnjBhS/L5DqEvnGXzDlbFxn2KtMfZWtEIJtjv6Y=" },
        { @"app\engine\rules.ps1", "ZwiLcBCWmkZLXa1rQr3ImQf//5iT1NlCOlZoopJKzos=" },
        { @"app\engine\server.ps1", "p2URwe8f/rL9OmgSVNZ2P2+qMJi8hvPZnB+EgEx+IFw=" },
        { @"app\engine\startup.ps1", "9NdDJuNia9pvRrNiI+25fac3LXW8qluVm9AdltuUcg8=" },
        { @"app\engine\treemap.cs", "p1K73phpNXoP4qXNQndGEjYSPRmJr+twoGO6BE0FFd0=" },
        { @"app\web\app.js", "zK0Nk1TltIQl+SC92PnsgFq2ZmG1vZa13kSsTs9hflc=" },
        { @"app\web\dedup.js", "T7/kyfF346OxHUoniFnSzeWsheiyIVC3z3a+x0PJDQs=" },
        { @"app\web\index.html", "AWziPCUEAMBlmHULNkr5s0nZvZK2+J/RIM0HQVHhe54=" },
        { @"app\web\memory.js", "4aJmXPPckSlAuUjxIJ9/qUMWSOOU84aA263S+Jwj9Ko=" },
        { @"app\web\style.css", "7imJwRR9pfsREMmprE4Ddggt3qDt5L9K8ybkg2eQIXg=" },
        { @"app\web\treemap.js", "vGB5XDQneOD5nIfKR+uVwUa+mOZxNp8S1n3zmorER3Y=" },
    };

    private static void CheckPackage(string home, List<FileStream> locked)
    {
        foreach (string dir in new[] { "app", @"app\engine", @"app\web" })
            if ((File.GetAttributes(Path.Combine(home, dir)) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException();

        using (var sha = SHA256.Create())
        {
            foreach (var entry in Files)
            {
                string path = Path.Combine(home, entry.Key);
                if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException();
                var stream = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read);
                locked.Add(stream);
                if (Convert.ToBase64String(sha.ComputeHash(stream)) != entry.Value) throw new InvalidDataException();
            }
        }
        // Keep the optional CLI and desktop application on the same engine sources.
        foreach (string file in Directory.GetFiles(Path.Combine(home, @"app\engine"), "*.cs"))
            if (!Files.ContainsKey(@"app\engine\" + Path.GetFileName(file))) throw new InvalidDataException();
    }

    private static void Run(bool noOpen)
    {
        // All four modules are fixed managed resources, never supplied by the command line or HTTP.
        using (Runspace space = RunspaceFactory.CreateRunspace())
        {
            space.ApartmentState = System.Threading.ApartmentState.STA;
            space.ThreadOptions = PSThreadOptions.UseCurrentThread;
            space.Open();
            space.SessionStateProxy.SetVariable("ErrorActionPreference", ActionPreference.Stop);
            foreach (string name in new[] { "rules.ps1", "startup.ps1", "memory.ps1", "server.ps1" })
            {
                using (Stream input = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
                using (var reader = new StreamReader(input))
                using (var command = PowerShell.Create())
                {
                    command.Runspace = space;
                    command.AddScript(reader.ReadToEnd(), false);
                    if (name == "server.ps1" && noOpen) command.AddArgument("-NoOpen");
                    command.Invoke();
                }
            }
        }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        bool noOpen = args.Length == 1 && args[0] == "--no-open";
        if (args.Length != 0 && !noOpen) return 2;
        string message = "程序文件缺失、被占用或与启动器版本不一致。请重新完整解压官方 ZIP，保留净界.exe 和同目录的 app 文件夹。";
        var locked = new List<FileStream>();
        try
        {
            string home = AppDomain.CurrentDomain.BaseDirectory;
            Directory.SetCurrentDirectory(home);
            CheckPackage(home, locked);
            message = "无法启动净界。请检查 Windows PowerShell 5.1、.NET Framework 和默认浏览器是否可用。";
            Run(noOpen);
            return 0;
        }
        catch (Exception)
        {
            if (noOpen) Console.Error.WriteLine("DiskSweep startup failed. Check package integrity and Windows PowerShell 5.1.");
            else MessageBox.Show(message, "净界 DiskSweep", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return 1;
        }
        finally
        {
            foreach (FileStream file in locked) file.Dispose();
        }
    }
}
