// PC Hub - PCHub.exe
// Small native host compiled on the user's PC (by Setup.ps1) so the app opens like a normal program:
// own icon, own name in the UAC prompt and taskbar, no PowerShell console window.
// It hosts PowerShell in-process and runs app\Launcher.ps1. C# 5, ASCII only.
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Management.Automation;
using System.Management.Automation.Runspaces;

[assembly: AssemblyTitle("PC Hub")]
[assembly: AssemblyProduct("PC Hub")]
[assembly: AssemblyDescription("PC Hub")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]

namespace PCHubLauncher
{
    internal static class Program
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

        [STAThread]
        private static int Main(string[] args)
        {
            string root = AppDomain.CurrentDomain.BaseDirectory;
            string launcher = Path.Combine(Path.Combine(root, "app"), "Launcher.ps1");
            if (!File.Exists(launcher))
            {
                MessageBoxW(IntPtr.Zero, "Os arquivos do PC Hub n\u00e3o foram encontrados em:\n" + root + "\n\nReinstale pelo comando do GitHub.", "PC Hub", 0x10);
                return 2;
            }

            // same effect as "powershell.exe -ExecutionPolicy Bypass", only for this process
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");

            try
            {
                InitialSessionState iss = InitialSessionState.CreateDefault();
                using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
                {
                    rs.ThreadOptions = PSThreadOptions.UseCurrentThread; // this thread is STA (needed by WPF)
                    rs.Open();
                    using (PowerShell ps = PowerShell.Create())
                    {
                        ps.Runspace = rs;
                        ps.AddCommand(launcher);
                        foreach (string a in args)
                        {
                            string x = a.ToLowerInvariant();
                            if (x == "--no-update") ps.AddParameter("NoUpdate");
                            else if (x == "--uninstall") ps.AddParameter("Uninstall");
                            else if (x == "--silent") ps.AddParameter("Silent");
                            else if (x == "--selftest") ps.AddParameter("SelfTest");
                        }
                        ps.Invoke();
                    }
                }
            }
            catch (Exception ex)
            {
                try
                {
                    string log = Path.Combine(Path.Combine(root, "data"), "launcher-error.log");
                    File.AppendAllText(log, DateTime.Now.ToString("s") + " " + ex + "\r\n");
                }
                catch { }
                MessageBoxW(IntPtr.Zero, "O PC Hub encontrou um erro ao abrir:\n\n" + ex.Message, "PC Hub", 0x10);
                return 1;
            }
            return 0;
        }
    }
}
