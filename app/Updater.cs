using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Windows.Forms;

// Automatic updates. A file is used only if it is newer and signed with the private key kept by the developer (see release.sh),
// so taking over the download page is not enough to run code on the user's PC.
static class Updater
{
    const string Modulus = "xRf0aFfIJXoHxdrUOLB+jPzEs0Bc6Bbdaem8ZBmp771qR6/alGFBAPr3WiDMQLBkwNGph733QgQmDwgTPm270dEeDBZNeW5vtCYVOL6E2jnZ4uuOcWsCsd5wfX4MHo/0mnLskgoRErFISv4q3iXhDPklOtMzPwuiRHI852DxcCyxQI1UmngHpWoZ4gGjSNLwG0WvqEnlJNJjRfAB/jJrY5nXN/EIfJG/IEO9EOtpRCIPpd7p62RBXsxq4Zcv07V4yHMgndYn3mc40AD5bt63AmxtvKVNvSso7DVS7F9w7kFpw8p494uEBX0ONSNnLNTlcpedE9Jw0NiCKF1nH3JEBhWSSN+BddJnr7qpUwWj0AFcRqe0kmvO8KSUpw57Ax/pGaW3WvaVxtdMCP+J+XtbsOKFi+hKUPA9/9EMMspuqZrzil1S6MlqZ5Ark/aw0yPYE+wys9ZpxRmM6zoAKeTD6yGPmLg7HNcH4kCxBW1u9oQKCAMg1nGGX5hrO3Ymkwr1";
    static string Url => Environment.GetEnvironmentVariable("TRENDGUARD_UPDATE_URL") ?? "https://github.com/tusshr/trendguard/releases/latest/download/";
    public static readonly string Home = Path.Combine(Mt5.Root, "TrendGuard.exe");
    static readonly string New = Home + ".new", Old = Home + ".old";
    public static Version Mine => typeof(Updater).Assembly.GetName().Version;

    public static bool NewerInstalled()
    {
        if (!File.Exists(Home) || string.Equals(Application.ExecutablePath, Home, StringComparison.OrdinalIgnoreCase)) return false;
        return Version.TryParse(FileVersionInfo.GetVersionInfo(Home).FileVersion, out var v) && v > Mine;
    }
    // release.txt: version, SHA-256 of TrendGuard.exe, signature of both.
    public static bool Fetch()
    {
        using (var w = new WebClient())
        {
            var l = w.DownloadString(Url + "release.txt").Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            if (l.Length != 3 || !Version.TryParse(l[0], out var v) || v <= Mine) return false;
            using (var rsa = new RSACryptoServiceProvider())
            {
                rsa.ImportParameters(new RSAParameters { Modulus = Convert.FromBase64String(Modulus), Exponent = new byte[] { 1, 0, 1 } });
                if (!rsa.VerifyData(Encoding.ASCII.GetBytes("TrendGuard|" + l[0] + "|" + l[1]), Convert.FromBase64String(l[2]), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)) return false;
            }
            byte[] exe = w.DownloadData(Url + "TrendGuard.exe");
            using (var h = SHA256.Create()) if (string.Concat(h.ComputeHash(exe).Select(b => b.ToString("x2"))) != l[1]) return false;
            File.WriteAllBytes(New, exe); return true;
        }
    }
    public static void Swap(bool visible)
    {
        File.Delete(Old); File.Move(Home, Old);   // Windows lets a running program be renamed, not replaced
        try { File.Move(New, Home); Process.Start(Home, visible ? "--updated" : "--updated --background"); }
        catch { if (File.Exists(Home)) File.Delete(Home); File.Move(Old, Home); throw; }
    }
}
