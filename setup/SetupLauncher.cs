using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows.Forms;

internal static class SetupLauncher
{
    private const string Payload = "67CinemaOffline.zip";

    [STAThread]
    private static int Main(string[] args)
    {
        bool verifyOnly = (args.Length == 1 || args.Length == 2) && args[0] == "--verify-payload";
        if (args.Length != 0 && !verifyOnly)
            return 2;

        string temp = new DirectoryInfo(Path.GetTempPath()).FullName;
        string work = Path.GetFullPath(Path.Combine(temp, "67Cinema-setup-" + Guid.NewGuid().ToString("N")));
        try
        {
            Directory.CreateDirectory(work);
            string archive = Path.Combine(work, "offline.zip");
            using (Stream embedded = Assembly.GetExecutingAssembly().GetManifestResourceStream(Payload))
            {
                if (embedded == null)
                    throw new InvalidDataException("The embedded installer files are missing.");
                using (FileStream output = File.Create(archive))
                    embedded.CopyTo(output);
            }

            if (verifyOnly && args.Length == 2)
            {
                using (SHA256 sha256 = SHA256.Create())
                using (FileStream input = File.OpenRead(archive))
                {
                    string actual = BitConverter.ToString(sha256.ComputeHash(input)).Replace("-", "");
                    if (!String.Equals(actual, args[1], StringComparison.OrdinalIgnoreCase))
                        return 3;
                }
            }
            ZipFile.ExtractToDirectory(archive, work);
            string package = Path.Combine(work, "67Cinema-Windows");
            string setup = Path.Combine(package, "Setup-67Cinema.ps1");
            foreach (string file in new[] {
                "Setup-67Cinema.ps1", "Install-67CinemaFiles.ps1", @"dependencies\mpv.7z",
                @"dependencies\aria2.zip", @"dependencies\python.zip", @"app\version.txt"
            })
            {
                if (!File.Exists(Path.Combine(package, file)))
                    throw new InvalidDataException("The installer is incomplete.");
            }
            if (verifyOnly)
                return 0;

            string powershell = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe"
            );
            var options = new ProcessStartInfo(powershell,
                "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + setup + "\"")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = package,
            };
            using (Process child = Process.Start(options))
            {
                child.WaitForExit();
                return child.ExitCode;
            }
        }
        catch (Exception)
        {
            if (!verifyOnly)
                MessageBox.Show("无法启动安装器。请重新下载，或检查临时目录的可用空间。\r\nCould not open setup. Try downloading again or check free space.",
                    "67影院 / 67 Cinema", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            try
            {
                if (String.Equals(new DirectoryInfo(work).Parent.FullName.TrimEnd(Path.DirectorySeparatorChar),
                    temp.TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase)
                    && Directory.Exists(work) && (File.GetAttributes(work) & FileAttributes.ReparsePoint) == 0)
                    Directory.Delete(work, true);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
