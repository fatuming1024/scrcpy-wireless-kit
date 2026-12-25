// scrcpy-wireless.exe - tiny launcher that carries the app icon.
// Runs app\scrcpy-gui.ps1 inside this process with the PowerShell engine that
// ships with Windows (System.Management.Automation), so no hidden
// "powershell.exe -ExecutionPolicy Bypass" child is started. That command line
// is what antivirus heuristics flag as a script dropper.
// Built by launcher\build.ps1 with the C# compiler that ships with Windows
// (.NET Framework 4.x csc.exe); no extra SDK is needed.

using System;
using System.Globalization;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("scrcpy Wireless Kit")]
[assembly: AssemblyProduct("scrcpy Wireless Kit")]
[assembly: AssemblyDescription("Launcher for scrcpy over Android Wireless debugging")]
[assembly: AssemblyVersion("1.1.5.0")]
[assembly: AssemblyFileVersion("1.1.5.0")]

static class Program
{
    const string Title = "scrcpy Wireless Kit";

    [STAThread]
    static int Main()
    {
        bool ko = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ko";
        string root = AppDomain.CurrentDomain.BaseDirectory;
        string app  = Path.Combine(root, "app");
        string gui  = Path.Combine(app, "scrcpy-gui.ps1");

        if (!File.Exists(gui) || !File.Exists(Path.Combine(app, "adb.exe")))
        {
            MessageBox.Show(
                ko ? "app 폴더를 찾을 수 없습니다.\nzip 파일의 압축을 모두 푼 뒤, scrcpy-wireless.exe와 app 폴더를 같은 위치에 두고 실행하세요."
                   : "The 'app' folder was not found.\nExtract the whole zip and keep scrcpy-wireless.exe next to the 'app' folder.",
                Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return 1;
        }

        // The GUI reopens itself through this exe (language button).
        Environment.SetEnvironmentVariable("SCRCPY_KIT_LAUNCHER", Assembly.GetExecutingAssembly().Location);
        // Execution policy "Bypass" for this process only: this variable is
        // exactly what powershell.exe -ExecutionPolicy Bypass sets, and a Group
        // Policy setting still wins over it. Needed because the zip came from
        // the internet, so its .ps1 files carry the downloaded-file mark.
        Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");
        Environment.CurrentDirectory = app;

        try
        {
            InitialSessionState iss = InitialSessionState.CreateDefault();
            // WPF needs STA; run on this [STAThread] thread so window events and
            // timers fire where the script's runspace lives.
            iss.ApartmentState = ApartmentState.STA;
            iss.ThreadOptions  = PSThreadOptions.UseCurrentThread;

            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    // As a command (not script text) so $PSScriptRoot,
                    // $PSCommandPath and $MyInvocation work as with -File.
                    ps.AddCommand(gui);
                    ps.Invoke();
                }
            }
            return 0;
        }
        catch (Exception e)
        {
            MessageBox.Show(
                (ko ? "실행하지 못했습니다. app\\start.bat으로 실행해 보세요.\n\n"
                    : "Could not start. Try app\\start.bat instead.\n\n") + e.Message,
                Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
