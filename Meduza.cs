// Meduza.exe: opens the Meduza window (window.ps1 next to this exe) without a console window.
// Built by install.ps1 with the C# compiler that ships with Windows (.NET Framework 4).
using System;
using System.Diagnostics;
using System.IO;

[assembly: System.Reflection.AssemblyTitle("Meduza")]
[assembly: System.Reflection.AssemblyProduct("Meduza - Outplayed clip compressor")]

static class Launcher
{
    static void Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        string script = Path.Combine(dir, "window.ps1");
        if (!File.Exists(script))
        {
            System.Windows.Forms.MessageBox.Show("window.ps1 is missing next to Meduza.exe. Run install.ps1 again.", "Meduza");
            return;
        }
        var psi = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "conhost.exe"),
            "--headless powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File \"" + script + "\"");
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        Process.Start(psi);
    }
}
