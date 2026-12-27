using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows.Forms;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(baseDir, "\u535a\u5ba2\u52a9\u624b.ps1");
            if (!File.Exists(script))
            {
                MessageBox.Show("\u627e\u4e0d\u5230\u811a\u672c\uff1a\n" + script, "\u535a\u5ba2\u52a9\u624b", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }

            string systemDir = Environment.GetFolderPath(Environment.SpecialFolder.System);
            string ps = Path.Combine(systemDir, @"WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(ps))
            {
                ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), @"System32\WindowsPowerShell\v1.0\powershell.exe");
            }
            if (!File.Exists(ps))
            {
                MessageBox.Show("\u627e\u4e0d\u5230 PowerShell\u3002", "\u535a\u5ba2\u52a9\u624b", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }

            StringBuilder arguments = new StringBuilder();
            arguments.Append("-NoProfile -ExecutionPolicy Bypass -STA -File \"");
            arguments.Append(script.Replace("\"", "\\\""));
            arguments.Append("\"");
            foreach (string a in args)
            {
                arguments.Append(" \"").Append(a.Replace("\"", "\\\"")).Append("\"");
            }

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = ps;
            psi.Arguments = arguments.ToString();
            psi.WorkingDirectory = baseDir;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show("\u535a\u5ba2\u52a9\u624b\u542f\u52a8\u5931\u8d25\uff1a\n" + ex.Message, "\u535a\u5ba2\u52a9\u624b", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
