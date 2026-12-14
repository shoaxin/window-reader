using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

static class Program
{
    static string logPath;
    static void Log(string text)
    {
        try
        {
            if (logPath == null)
            {
                string dir = Path.Combine(Path.GetTempPath(), "WindowReader");
                Directory.CreateDirectory(dir);
                logPath = Path.Combine(dir, "launch.log");
            }
            File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + text + "\r\n");
        }
        catch { }
    }

    static void Extract(string resName, string dest)
    {
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(resName))
        {
            if (s == null) throw new Exception("缺少内嵌资源: " + resName);
            using (FileStream fs = new FileStream(dest, FileMode.Create, FileAccess.Write))
            {
                s.CopyTo(fs);
            }
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            Log("launcher start args=" + args.Length);
            string exe = Assembly.GetExecutingAssembly().Location;
            string exeDir = Path.GetDirectoryName(exe);
            string script = Path.Combine(exeDir, "app.ps1");
            string workDir = exeDir;

            if (!File.Exists(script))
            {
                Log("app.ps1 not next to exe, extracting");
                string dir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WindowReader");
                Directory.CreateDirectory(dir);
                script = Path.Combine(dir, "app.ps1");
                Extract("AppScript", script);
                string ico = Path.Combine(dir, "icon.ico");
                if (!File.Exists(ico)) { try { Extract("AppIcon", ico); } catch { } }
                string oldSettings = Path.Combine(exeDir, "settings.json");
                string newSettings = Path.Combine(dir, "settings.json");
                if (File.Exists(oldSettings) && !File.Exists(newSettings))
                {
                    try { File.Copy(oldSettings, newSettings); } catch { }
                }
                workDir = dir;
            }

            string ps = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(ps)) throw new Exception("找不到 powershell.exe");
            Log("exe=" + exe + " script=" + script + " workDir=" + workDir);

            string argument = "-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + script + "\"";
            foreach (string a in args)
            {
                argument += " \"" + a.Replace("\"", "\\\"") + "\"";
            }

            ProcessStartInfo info = new ProcessStartInfo(ps, argument);
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            info.WorkingDirectory = workDir;
            info.RedirectStandardError = true;

            using (Process p = Process.Start(info))
            {
                Log("child pid=" + p.Id);
                p.ErrorDataReceived += (s, e) =>
                {
                    if (!string.IsNullOrEmpty(e.Data)) Log("child stderr: " + e.Data);
                };
                p.BeginErrorReadLine();
                if (args.Length > 0)
                {
                    p.WaitForExit();
                    Log("child exit=" + p.ExitCode);
                    return p.ExitCode;
                }
            }
            return 0;
        }
        catch (Exception ex)
        {
            Log("ERROR " + ex);
            try
            {
                MessageBox.Show("窗口阅读启动失败：" + ex.Message, "窗口阅读",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch { }
            return 1;
        }
    }
}
