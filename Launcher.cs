using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("CSGO2CS2 Demo Converter")]
[assembly: AssemblyProduct("CSGO2CS2 Demo Converter")]
[assembly: AssemblyDescription("Standalone CS:GO (Source 1) to CS2 .dem converter")]
[assembly: AssemblyVersion("1.1.2.0")]
[assembly: AssemblyFileVersion("1.1.2.0")]

internal static class Launcher
{
    [STAThread]
    private static int Main(string[] args)
    {
        var appDirectory = AppDomain.CurrentDomain.BaseDirectory;
        var script = Path.Combine(appDirectory, "CSGO2CS2.ps1");
        var localNode = Path.Combine(appDirectory, "node.exe");
        var node = File.Exists(localNode) ? localNode : "node.exe";

        if (!File.Exists(script))
        {
            MessageBox.Show("CSGO2CS2.ps1 was not found.", "CSGO2CS2 Demo Converter", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        var validateUi = Array.Exists(args, value => String.Equals(value, "--validate-ui", StringComparison.OrdinalIgnoreCase));
        var demoPath = "";
        foreach (var arg in args)
        {
            if (String.IsNullOrWhiteSpace(arg)) continue;
            var trimmed = arg.Trim().Trim('"');
            if (trimmed.StartsWith("-", StringComparison.Ordinal)) continue;
            if (File.Exists(trimmed) || trimmed.EndsWith(".dem", StringComparison.OrdinalIgnoreCase))
            {
                demoPath = trimmed;
                break;
            }
        }

        try
        {
            Environment.CurrentDirectory = appDirectory;
            var initialState = InitialSessionState.CreateDefault();
            initialState.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            using (var runspace = RunspaceFactory.CreateRunspace(initialState))
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                using (var powerShell = PowerShell.Create())
                {
                    powerShell.Runspace = runspace;
                    powerShell.AddCommand(script).AddParameter("NodePath", node);
                    if (!String.IsNullOrWhiteSpace(demoPath)) powerShell.AddParameter("DemoPath", demoPath);
                    if (validateUi) powerShell.AddParameter("ValidateUi");
                    var output = powerShell.Invoke();
                    if (validateUi)
                    {
                        foreach (var value in output) Console.WriteLine(value == null ? String.Empty : value.ToString());
                    }
                    if (powerShell.Streams.Error.Count > 0)
                    {
                        var errors = new StringBuilder();
                        foreach (var error in powerShell.Streams.Error) errors.AppendLine(error.ToString());
                        throw new InvalidOperationException(errors.ToString().Trim());
                    }
                }
            }
            return 0;
        }
        catch (Exception ex)
        {
            if (validateUi) Console.Error.WriteLine(ex.ToString());
            else MessageBox.Show("Could not start CSGO2CS2 Demo Converter:\r\n" + ex.Message, "CSGO2CS2 Demo Converter", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
