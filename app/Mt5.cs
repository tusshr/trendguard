using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

// Saved choices. The password is encrypted by Windows for this user only.
class Settings
{
    public string Login = "", Server = "", Secret = "", Version = "";
    public bool On, Stopping, Autostart = true;
    public double FirstEquity;
    static string FilePath => Path.Combine(Mt5.Root, "settings.txt");

    public static Settings Load()
    {
        var s = new Settings();
        if (!File.Exists(FilePath)) return s;
        var v = Mt5.Parse(File.ReadAllLines(FilePath));
        string G(string k) => v.TryGetValue(k, out var x) ? x : "";
        s.Login = G("login"); s.Server = G("server"); s.Secret = G("secret"); s.Version = G("version");
        s.On = G("on") == "1"; s.Stopping = G("stopping") == "1"; s.Autostart = G("autostart") != "0";
        double.TryParse(G("first"), NumberStyles.Float, CultureInfo.InvariantCulture, out s.FirstEquity);
        return s;
    }
    public void Save()
    {
        Directory.CreateDirectory(Mt5.Root);
        string tmp = FilePath + ".tmp";
        File.WriteAllLines(tmp, new[] { "login=" + Login, "server=" + Server, "secret=" + Secret, "version=" + Version, "on=" + (On ? 1 : 0), "stopping=" + (Stopping ? 1 : 0),
            "autostart=" + (Autostart ? 1 : 0), "first=" + FirstEquity.ToString(CultureInfo.InvariantCulture) });
        if (File.Exists(FilePath)) File.Replace(tmp, FilePath, null); else File.Move(tmp, FilePath);
    }
    public string Password
    {
        get
        {
            try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(Secret), null, DataProtectionScope.CurrentUser)); }
            catch (Exception e) when (e is CryptographicException || e is FormatException) { return ""; }
        }
        set { Secret = Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(value), null, DataProtectionScope.CurrentUser)); }
    }
}

// What the bot last reported (TrendGuard.mq5, Status()).
class Status
{
    readonly Dictionary<string, string> v;
    readonly DateTime written;
    public double Age => (DateTime.UtcNow - written).TotalSeconds;
    public bool Fresh => Age < 20;   // asked each time, so an old report cannot keep looking new
    public readonly List<(DateTime when, double result)> Trades = new List<(DateTime, double)>();
    public Status(string[] lines, DateTime written)
    {
        v = Mt5.Parse(lines); this.written = written;
        foreach (var l in lines.Where(l => l.StartsWith("trade=")))
        {
            var p = l.Substring(6).Split('|');
            if (p.Length == 2 && long.TryParse(p[0], out var t)) Trades.Add((DateTimeOffset.FromUnixTimeSeconds(t).LocalDateTime, Mt5.Num(p[1])));   // Exness server time is UTC
        }
    }
    public string Text(string k) => v.TryGetValue(k, out var x) ? x : "";
    public double Num(string k) => Mt5.Num(Text(k));
    public bool Is(string k) => Text(k) == "1" || Text(k) == "true";
}

// Runs a private copy of MetaTrader 5, so the user's own MetaTrader and accounts are never touched.
static class Mt5
{
    const string Installer = "https://download.mql5.com/cdn/web/exness.technologies.ltd/mt5/exness5setup.exe";
    public static readonly string Root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TrendGuard");
    static readonly string Dir = Path.Combine(Root, "MT5"), Exe = Path.Combine(Dir, "terminal64.exe"), Data = Path.Combine(Dir, "MQL5", "Files");
    static readonly string Ini = Path.Combine(Dir, "start.ini"), StatusFile = Path.Combine(Data, "TrendGuard.status"), StopFile = Path.Combine(Data, "TrendGuard.stop");
    static string LogFile => Path.Combine(Dir, "logs", DateTime.Now.ToString("yyyyMMdd", CultureInfo.InvariantCulture) + ".log");
    static string logAtStart = ""; static long logOffset;
    public static DateTime Started = DateTime.MinValue;

    public static double Num(string s) => double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : 0;
    public static Dictionary<string, string> Parse(string[] lines)
    {
        var d = new Dictionary<string, string>();
        foreach (var l in lines) { int i = l.IndexOf('='); if (i > 0) d[l.Substring(0, i)] = l.Substring(i + 1).Trim(); }
        return d;
    }

    //--- setup
    static string FindInstalled()
    {
        string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        return new[] { "MetaTrader 5 EXNESS", "MetaTrader 5 Exness" }.Select(n => Path.Combine(pf, n)).FirstOrDefault(d => File.Exists(Path.Combine(d, "terminal64.exe")));
    }
    public static void Prepare(Action<string> say)
    {
        Directory.CreateDirectory(Root);
        if (!File.Exists(Exe))
        {
            string src = FindInstalled(); bool ours = src == null;
            if (ours)
            {
                say("Downloading MetaTrader 5 from Exness…");
                string setup = Path.Combine(Root, "exness5setup.exe");
                using (var w = new WebClient()) w.DownloadFile(Installer, setup);
                say("Installing MetaTrader 5. If Windows asks for permission, choose Yes.");
                using (var p = Process.Start(new ProcessStartInfo(setup, "/auto") { UseShellExecute = true }))
                    if (p != null && !p.WaitForExit(15 * 60000)) throw new IOException("The MetaTrader 5 installer did not finish.");
                for (int i = 0; i < 60 && (src = FindInstalled()) == null; i++) Thread.Sleep(1000);
                if (src == null) throw new IOException("MetaTrader 5 was not installed.");
                Thread.Sleep(5000);   // the installer opens MetaTrader when it finishes
                foreach (var p in Running(Path.Combine(src, "terminal64.exe"))) Quit(p);
                File.Delete(setup);
            }
            say("Getting things ready…");
            string part = Dir + ".part"; if (Directory.Exists(part)) Directory.Delete(part, true);
            Copy(src, part); Directory.Move(part, Dir);   // renamed last, so a half-finished copy is never used
        }
        string bot = Path.Combine(Dir, "MQL5", "Experts", "TrendGuard"); Directory.CreateDirectory(bot); Directory.CreateDirectory(Data);
        using (var r = typeof(Mt5).Assembly.GetManifestResourceStream("bot")) using (var f = File.Create(Path.Combine(bot, "TrendGuard.ex5"))) r.CopyTo(f);
    }
    // Program files only: no accounts, charts, history or settings from the user's own MetaTrader.
    static void Copy(string from, string to)
    {
        var skip = new[] { "bases", "tester", "logs", "profiles", "mql5" };
        Directory.CreateDirectory(to);
        foreach (var f in Directory.GetFiles(from)) if (Regex.IsMatch(Path.GetFileName(f), @"^(terminal64\.exe|terminal\.ico|.*\.dll)$", RegexOptions.IgnoreCase)) File.Copy(f, Path.Combine(to, Path.GetFileName(f)), true);
        foreach (var d in Directory.GetDirectories(from))
        {
            string n = Path.GetFileName(d);
            if (skip.Contains(n.ToLowerInvariant())) continue;
            if (n.ToLowerInvariant() == "config")
            {
                Directory.CreateDirectory(Path.Combine(to, n));
                foreach (var f in new[] { "terminal.lic", "servers.dat", "settings.ini", "dnsperf.dat" }.Where(f => File.Exists(Path.Combine(d, f)))) File.Copy(Path.Combine(d, f), Path.Combine(to, n, f), true);   // Exness branding and server list
            }
            else CopyAll(d, Path.Combine(to, n));
        }
    }
    static void CopyAll(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var f in Directory.GetFiles(from)) File.Copy(f, Path.Combine(to, Path.GetFileName(f)), true);
        foreach (var d in Directory.GetDirectories(from)) CopyAll(d, Path.Combine(to, Path.GetFileName(d)));
    }

    //--- running
    static List<Process> Running(string exe)
    {
        var l = new List<Process>();
        foreach (var p in Process.GetProcessesByName("terminal64"))
            try { if (string.Equals(p.MainModule.FileName, exe, StringComparison.OrdinalIgnoreCase)) l.Add(p); }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception || e is InvalidOperationException) { }   // someone else's, or just closed
        return l;
    }
    [System.Runtime.InteropServices.DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int how);
    static bool tidied;
    public static void Minimize()   // once per start: the user only needs our window
    {
        if (tidied) return;
        foreach (var p in Running(Exe)) if (p.MainWindowHandle != IntPtr.Zero) { ShowWindow(p.MainWindowHandle, 6); tidied = true; }
    }
    public static bool IsRunning => Running(Exe).Count > 0;
    static void Quit(Process p)
    {
        try { p.CloseMainWindow(); if (!p.WaitForExit(5000)) { p.Kill(); p.WaitForExit(5000); } }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception || e is InvalidOperationException) { }
    }
    public static void Launch(Settings s)
    {
        string charts = Path.Combine(Dir, "MQL5", "Profiles", "Charts");   // old charts would start a second copy of the bot
        if (Directory.Exists(charts)) foreach (var f in Directory.GetFiles(charts, "*.chr", SearchOption.AllDirectories)) File.Delete(f);
        File.Delete(StatusFile);
        if (!s.Stopping) File.Delete(StopFile);
        File.WriteAllText(Ini, $"[Common]\r\nLogin={s.Login}\r\nPassword={s.Password}\r\nServer={s.Server}\r\nKeepPrivate=1\r\n[Experts]\r\nAllowLiveTrading=1\r\nEnabled=1\r\nAccount=0\r\nProfile=0\r\n"
            + "[StartUp]\r\nExpert=TrendGuard\\TrendGuard\r\nSymbol=XAUUSDm\r\nPeriod=H1\r\n", Encoding.Default);
        logAtStart = LogFile; logOffset = File.Exists(logAtStart) ? new FileInfo(logAtStart).Length : 0; Started = DateTime.UtcNow; tidied = false;
        Process.Start(new ProcessStartInfo(Exe, "/portable /config:start.ini") { WorkingDirectory = Dir, UseShellExecute = false })?.Dispose();
    }
    public static void ForgetIni() { try { File.Delete(Ini); } catch (IOException) { } }   // it holds the password in plain text
    public static void Quit() { foreach (var p in Running(Exe)) Quit(p); ForgetIni(); }
    public static void AskToStop() { Directory.CreateDirectory(Data); File.WriteAllText(StopFile, ""); }

    public static Status Read()
    {
        try
        {
            if (!File.Exists(StatusFile)) return null;
            var written = File.GetLastWriteTimeUtc(StatusFile);
            string[] l; using (var f = new FileStream(StatusFile, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) using (var r = new StreamReader(f)) l = r.ReadToEnd().Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries);
            return l.Contains("end=1") ? new Status(l, written) : null;
        }
        catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { return null; }   // being replaced right now; the next look gets it
    }
    // True when the newest login result since we started MetaTrader is a refusal.
    public static bool LoginRefused()
    {
        try
        {
            string log = LogFile; if (!File.Exists(log)) return false;
            using (var f = new FileStream(log, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                if (log == logAtStart) f.Position = Math.Min(logOffset, f.Length);
                using (var r = new StreamReader(f, Encoding.Unicode))
                {
                    var m = Regex.Matches(r.ReadToEnd(), @"authorized on|authorization on \S+ failed \(([^)]*)\)");
                    return m.Count > 0 && Regex.IsMatch(m[m.Count - 1].Value, "Invalid|disabled", RegexOptions.IgnoreCase);
                }
            }
        }
        catch (IOException) { return false; }
    }
    // Clears the 10% loss halt. The bot sees the file go and starts fresh.
    public static void Reset(Settings s)
    {
        string d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MetaQuotes", "Terminal", "Common", "Files");
        if (Directory.Exists(d)) foreach (var f in Directory.GetFiles(d, $"TrendGuard_*_{s.Login}_XAUUSDm_260115.state")) File.Delete(f);
    }
}
