using System;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

static class Program
{
    [STAThread]
    static void Main(string[] args)
    {
        if (Updater.NewerInstalled()) { Process.Start(Updater.Home, string.Join(" ", args)); return; }   // an old download was opened again
        if (args.Contains("--updated")) Thread.Sleep(4000);   // let the version we replace close first
        using (var show = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\TrendGuardShow", out bool first))
        {
            if (!first) { show.Set(); return; }   // already open: bring that window forward
            Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new Main(show, args.Contains("--background")));
        }
    }
}

[ComImport, Guid("00021401-0000-0000-C000-000000000046")] class ShellLink { }
[ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
interface IShellLink   // Windows' shortcut maker; only the last method is used, the others hold its place
{
    void GetPath(); void GetIDList(); void SetIDList(); void GetDescription(); void SetDescription(); void GetWorkingDirectory(); void SetWorkingDirectory(); void GetArguments(); void SetArguments();
    void GetHotkey(); void SetHotkey(); void GetShowCmd(); void SetShowCmd(); void GetIconLocation(); void SetIconLocation(); void SetRelativePath(); void Resolve();
    void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
}

class Main : Form
{
    static readonly Color Green = Color.FromArgb(22, 101, 72), Amber = Color.FromArgb(146, 84, 14), Red = Color.FromArgb(165, 42, 42), Gray = Color.FromArgb(75, 85, 99), Ink = Color.FromArgb(31, 41, 55), Soft = Color.FromArgb(90, 99, 112);
    readonly Settings set = Settings.Load();
    readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer { Interval = 2000 };
    readonly NotifyIcon tray = new NotifyIcon { Text = "TrendGuard" };
    readonly Panel head = new Panel(), setup = new Panel(), home = new Panel();
    readonly Label title, sub, money, result, trade, history, error;
    readonly TextBox login = new TextBox(), password = new TextBox { UseSystemPasswordChar = true }, server = new TextBox();
    readonly CheckBox auto = new CheckBox { Text = "Start again by itself when I turn on this PC", AutoSize = true };
    readonly Button go = new Button(), save = new Button();
    readonly LinkLabel change = new LinkLabel { Text = "Use a different account", AutoSize = true };
    bool first, refused, busy, background, told, canReset; string problem; DateTime nextLaunch = DateTime.MinValue, nextUpdate = DateTime.UtcNow.AddSeconds(30); bool checking; Status last;

    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);

    public Main(EventWaitHandle show, bool background)
    {
        this.background = background;
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96); AutoScaleMode = AutoScaleMode.Dpi;
        Text = "TrendGuard"; Font = new Font("Segoe UI", 10f); BackColor = Color.White; ForeColor = Ink;
        FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false; StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(440, 610);
        Icon = tray.Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);

        head.SetBounds(0, 0, 440, 132); Controls.Add(head);
        title = Add(head, "", 24, 20, 392, 36, 17f, true); sub = Add(head, "", 24, 58, 392, 62, 10f); title.ForeColor = sub.ForeColor = Color.White;

        // First page: the demo account.
        setup.SetBounds(0, 132, 440, 478); Controls.Add(setup);
        Add(setup, "1.  Open a free practice account", 24, 18, 392, 24, 11f, true);
        Add(setup, "On the Exness website choose: Demo, Standard, MT5, USD, and a balance of 50000.", 24, 44, 392, 42).ForeColor = Soft;
        var link = new LinkLabel { Text = "Open the Exness website", AutoSize = true, Location = new Point(24, 88) }; link.LinkClicked += (s, e) => Process.Start("https://my.exness.com/pa/"); setup.Controls.Add(link);
        Add(setup, "2.  Type its details here", 24, 126, 392, 24, 11f, true);
        Field("Account number", login, 158); Field("Password (the trading password you chose)", password, 214); Field("Server, for example Exness-MT5Trial7", server, 270);
        error = Add(setup, "", 24, 328, 392, 64); error.ForeColor = Red;
        Style(save, "Save and start", 396, Green); save.Click += (s, e) => SaveAccount(); setup.Controls.Add(save);

        // Second page: how it is going.
        home.SetBounds(0, 132, 440, 478); Controls.Add(home);
        Add(home, "Practice money", 24, 16, 190, 20).ForeColor = Soft; money = Add(home, "", 24, 36, 195, 32, 15f, true);
        Add(home, "Result so far", 226, 16, 190, 20).ForeColor = Soft; result = Add(home, "", 226, 36, 195, 32, 15f, true);
        Add(home, "Trade now", 24, 84, 392, 20).ForeColor = Soft; trade = Add(home, "", 24, 106, 392, 44);
        Add(home, "Finished trades", 24, 162, 392, 20).ForeColor = Soft; history = Add(home, "", 24, 184, 392, 136);
        auto.Location = new Point(24, 330); auto.Checked = set.Autostart; auto.CheckedChanged += (s, e) => { set.Autostart = auto.Checked; set.Save(); Autostart(); }; home.Controls.Add(auto);
        change.Location = new Point(24, 358); change.LinkClicked += (s, e) => Page(true); home.Controls.Add(change);
        Style(go, "Start", 396, Green); go.Click += (s, e) => Toggle(); home.Controls.Add(go);

        tray.MouseClick += (s, e) => Reveal(); tray.BalloonTipClicked += (s, e) => Reveal(); tray.Visible = true;
        FormClosing += OnClose; FormClosed += (s, e) => tray.Visible = false;
        ResumeLayout(false); PerformLayout();

        login.Text = set.Login; server.Text = set.Server; Page(set.Login == ""); Draw();
        timer.Tick += (s, e) => Tick(); timer.Start();
        if (set.On && !set.Stopping && set.Version != Updater.Mine.ToString()) Start();   // just updated: put the new bot into MetaTrader
        var h = Handle;   // exists even while hidden, so other threads can reach this window
        ThreadPool.RegisterWaitForSingleObject(show, (o, t) => { try { BeginInvoke((Action)Reveal); } catch (InvalidOperationException) { } }, null, -1, false);
    }
    protected override void SetVisibleCore(bool value) { if (background && value) { background = false; value = false; } base.SetVisibleCore(value); }   // started with Windows: stay in the tray

    //--- small building blocks
    Label Add(Control to, string text, int x, int y, int w, int h, float size = 10f, bool bold = false)
    {
        var l = new Label { Text = text, Font = new Font("Segoe UI", size, bold ? FontStyle.Bold : FontStyle.Regular), UseMnemonic = false }; l.SetBounds(x, y, w, h); to.Controls.Add(l); return l;
    }
    void Field(string name, TextBox box, int y) { Add(setup, name, 24, y, 392, 20).ForeColor = Soft; box.AccessibleName = name; box.SetBounds(24, y + 21, 392, 26); setup.Controls.Add(box); }
    void Style(Button b, string text, int y, Color c) { b.Text = text; b.SetBounds(24, y, 392, 52); b.FlatStyle = FlatStyle.Flat; b.FlatAppearance.BorderSize = 0; b.BackColor = c; b.ForeColor = Color.White; b.Font = new Font("Segoe UI", 12f, FontStyle.Bold); b.Cursor = Cursors.Hand; }
    void Page(bool f) { first = f; setup.Visible = first; home.Visible = !first; AcceptButton = first ? save : null; Draw(); }
    void Reveal() { Show(); WindowState = FormWindowState.Normal; Activate(); }
    bool Ask(string text) => MessageBox.Show(this, text, "TrendGuard", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
    string Cash(double d, bool sign = false)
    {
        string c = last?.Text("currency"); c = string.IsNullOrEmpty(c) || c == "USD" ? "$" : c + " ";
        return (d < 0 ? "-" : sign && d > 0 ? "+" : "") + c + Math.Abs(d).ToString("#,0.00", CultureInfo.InvariantCulture);
    }

    //--- actions
    void SaveAccount()
    {
        string l = login.Text.Trim(), v = server.Text.Trim(), p = password.Text;
        bool same = l == set.Login && v == set.Server && set.Secret != "";
        if (!Regex.IsMatch(l, @"^\d{5,12}$")) { error.Text = "The account number should be only digits."; return; }
        if (!Regex.IsMatch(v, @"^Exness-MT5[A-Za-z0-9]*$", RegexOptions.IgnoreCase)) { error.Text = "Copy the server name exactly as Exness shows it, for example Exness-MT5Trial7."; return; }
        if (v.IndexOf("Trial", StringComparison.OrdinalIgnoreCase) < 0) { error.Text = "That is a real-money account. TrendGuard only works with a demo account, whose server name contains the word Trial."; return; }
        if (p == "" && !same) { error.Text = "Type the password of the demo account."; return; }
        if (p.IndexOfAny(new[] { '\r', '\n' }) >= 0) { error.Text = "The password cannot contain a line break."; return; }
        if (l != set.Login || v != set.Server) set.FirstEquity = 0;
        set.Login = l; set.Server = v; if (p != "") set.Password = p; password.Text = ""; error.Text = "";
        Page(false); Start();
    }
    void Start()
    {
        set.On = true; set.Stopping = false; set.Version = Updater.Mine.ToString(); set.Save(); problem = null; told = false; last = null; nextLaunch = DateTime.MinValue;
        Work(() => { Mt5.Quit(); Mt5.Prepare(Say); Install(); }, launch: true);
    }
    void Work(Action job, bool launch = false)
    {
        busy = true; Draw();
        Task.Run(job).ContinueWith(t =>
        {
            busy = false;
            if (t.IsFaulted) { var e = t.Exception.GetBaseException(); problem = e is System.ComponentModel.Win32Exception w && w.NativeErrorCode == 1223 ? "Windows did not get permission to install MetaTrader 5. Press Start and choose Yes." : e is System.Net.WebException ? "The download did not work. Check the internet, then press Start." : e.Message; set.On = false; set.Save(); }
            else if (launch) Launch();
            Draw();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }
    void Say(string s) => BeginInvoke((Action)(() => Banner(Amber, "Setting up", s)));
    void Launch()
    {
        nextLaunch = DateTime.UtcNow.AddSeconds(30);
        try { Mt5.Launch(set); } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException || e is System.ComponentModel.Win32Exception) { problem = "MetaTrader 5 could not start: " + e.Message; }
    }
    void Toggle()
    {
        if (!set.On) { Start(); return; }
        if (refused) { Page(true); Off(); return; }
        if (canReset)
        {
            if (Ask("The bot stopped because the account lost 10% from its best point.\n\nDo you want it to start trading again?")) { Mt5.Reset(set); return; }
            if (!Ask("Turn the bot off instead?")) return;
        }
        var s = Mt5.Read(); bool sure = s != null && s.Fresh && s.Is("connected") && s.Is("ready");
        if (!sure)
        {
            if (Mt5.IsRunning && set.FirstEquity > 0 && !Ask("The bot is not connected to Exness right now, so it cannot check for an open trade. An open trade would stay open with its safety stop.\n\nStop anyway?")) return;
            Off(); return;
        }
        if (s.Num("positions") > 0)
        {
            var a = MessageBox.Show(this, $"You have an open trade, now at {Cash(s.Num("profit"), true)}.\n\nYes: close the trade, then stop.\nNo: stop, but leave the trade open with its safety stop. The bot will not look after it.\nCancel: keep the bot running.", "TrendGuard", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
            if (a == DialogResult.Cancel) return;
            if (a == DialogResult.No) { Off(); return; }
        }
        set.Stopping = true; set.Save(); Mt5.AskToStop(); Draw();   // the bot confirms it is flat before we close MetaTrader
    }
    void Off() { set.On = set.Stopping = false; set.Save(); Work(Mt5.Quit); }
    // Keeps a copy in a fixed place, with a desktop icon, so the downloaded file can be deleted.
    void Install()
    {
        string me = Application.ExecutablePath, home = Updater.Home;
        if (!string.Equals(me, home, StringComparison.OrdinalIgnoreCase)) try { File.WriteAllBytes(home, File.ReadAllBytes(me)); } catch (IOException) { }
        Autostart();
        try
        {
            string lnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "TrendGuard.lnk");
            if (File.Exists(lnk)) return;
            var l = (IShellLink)new ShellLink(); l.SetPath(home); ((System.Runtime.InteropServices.ComTypes.IPersistFile)l).Save(lnk, true);
        }
        catch (Exception e) { Trace.WriteLine(e); }   // only a convenience; some PCs block scripting
    }
    void Autostart()
    {
        using (var k = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
            if (set.Autostart && set.Login != "") k.SetValue("TrendGuard", "\"" + Updater.Home + "\" --background"); else k.DeleteValue("TrendGuard", false);
    }
    void OnClose(object sender, FormClosingEventArgs e)
    {
        if (e.CloseReason != CloseReason.UserClosing || (!set.On && !busy)) return;
        e.Cancel = true; Hide();
        if (!told) { told = true; tray.ShowBalloonTip(5000, "TrendGuard is still working", "Click the green icon near the clock to open it. Press Stop to turn it off.", ToolTipIcon.Info); }
    }

    //--- every two seconds
    void Tick()
    {
        SetThreadExecutionState(set.On ? 0x80000001u : 0x80000000u);   // no sleep while the bot is on; the screen may still turn off
        if (busy) return;
        if (set.On)
        {
            last = Mt5.Read() ?? last; bool sure = last != null && last.Fresh && last.Is("connected") && last.Is("ready");
            if (sure || (DateTime.UtcNow - Mt5.Started).TotalSeconds > 60) Mt5.ForgetIni();
            if (sure && set.FirstEquity == 0) { set.FirstEquity = last.Num("equity"); set.Save(); }
            if (set.Stopping && sure && last.Is("stop") && last.Num("positions") == 0) { Off(); return; }
            Mt5.Minimize();
            if (!Mt5.IsRunning && DateTime.UtcNow > nextLaunch) Launch();   // closed by mistake, crashed, or the PC restarted
            // MetaTrader is open but the bot is not in it, for example after MetaTrader updated itself. The bot reports even when offline, so silence means it is gone.
            else if ((DateTime.UtcNow - Mt5.Started).TotalSeconds > 180 && (last == null || last.Age > 60) && !Mt5.LoginRefused()) { Work(Mt5.Quit, launch: true); return; }
        }
        CheckForUpdate();
        Draw();
    }
    // Every 6 hours, and never during a trade.
    void CheckForUpdate()
    {
        bool idle = !set.Stopping && (!set.On || last != null && last.Fresh && last.Is("ready") && last.Num("positions") == 0);
        if (checking || !idle || DateTime.UtcNow < nextUpdate || !File.Exists(Updater.Home)) return;
        checking = true; nextUpdate = DateTime.UtcNow.AddHours(6);
        Task.Run(Updater.Fetch).ContinueWith(t =>
        {
            checking = false;
            if (t.IsFaulted || !t.Result || busy) { var ignored = t.Exception; return; }   // offline or nothing new: try again later
            try { Updater.Swap(Visible); } catch (Exception e) when (e is IOException || e is UnauthorizedAccessException || e is System.ComponentModel.Win32Exception) { return; }
            tray.Visible = false; Application.Exit();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    //--- what the user sees
    void Banner(Color c, string t, string s) { head.BackColor = c; title.Text = t; sub.Text = s; tray.Text = ("TrendGuard: " + t).Substring(0, Math.Min(63, 12 + t.Length)); }
    void Draw()
    {
        if (busy) { go.Enabled = false; change.Visible = false; Banner(Amber, set.On ? "Setting up" : "Stopping", "One moment…"); return; }
        go.Enabled = !set.Stopping; go.Text = set.Stopping ? "Stopping…" : set.On ? "Stop" : "Start"; go.BackColor = set.On ? Gray : Green; change.Visible = !set.On; canReset = refused = false;
        if (first) { Banner(Green, "Welcome", "TrendGuard buys and sells gold for you with practice money. It never touches real money."); return; }
        var s = last; bool live = s != null && s.Fresh; double wait = (DateTime.UtcNow - Mt5.Started).TotalSeconds;
        if (s != null && s.Is("ready"))
        {
            double gain = s.Num("equity") - s.Num("paid"); money.Text = Cash(s.Num("equity")); result.Text = Cash(gain, true); result.ForeColor = gain < 0 ? Red : gain > 0 ? Green : Ink;
            trade.Text = s.Num("positions") > 0 ? $"Bought {s.Text("lots")} lots of gold at {s.Num("from"):#,0.00}. Now {Cash(s.Num("profit"), true)}.\nSells by itself at {s.Num("sl"):#,0.00} if the price falls." : "None";
            history.Text = s.Trades.Count == 0 ? "None yet" : string.Join("\n", s.Trades.Take(6).Select(t => $"{t.when:d MMM, HH:mm}     {Cash(t.result, true)}"));
        }
        else if (s == null) { money.Text = result.Text = trade.Text = "–"; history.Text = "–"; result.ForeColor = Ink; }

        if (!set.On) { if (problem != null) Banner(Red, "Could not start", problem); else Banner(Gray, "Off", "Press Start when you want the bot to trade."); }
        else if (Mt5.LoginRefused()) { refused = true; go.Text = "Type the details again"; Banner(Red, "Login not accepted", "Exness refused the account number, password or server."); }
        else if (set.Stopping) Banner(Amber, "Stopping", live && !s.Is("open") ? "The gold market is closed. The trade will be closed when it opens. Keep this PC on." : s != null && s.Num("positions") > 0 ? "Closing the trade first…" : "One moment…");
        else if (!live) Banner(Amber, wait < 180 ? "Starting" : "Taking too long", wait < 180 ? "Connecting to Exness. This can take a minute or two." : problem ?? "Press Stop, then Start. If it happens again, check that the account type is Standard.");
        else if (!s.Is("connected")) Banner(Amber, "No connection", "Check the internet. The bot keeps trying. An open trade keeps its safety stop.");
        else if (!s.Is("demo")) Banner(Red, "Not a demo account", "TrendGuard does not trade real money. Press Stop and use a demo account.");
        else if (!s.Is("ready")) Banner(Amber, s.Text("note") == "" ? "Starting" : "Waiting", s.Text("note").StartsWith("another copy") ? "The bot is already running for this account in another MetaTrader on this PC." : "Loading the account…");
        else if (s.Is("halted") || s.Is("bad")) { canReset = true; go.Text = "Start again or turn off"; Banner(Red, "Stopped for safety", s.Is("bad") ? "The bot lost its notes on past losses, so it will not buy. Press the button to choose." : "The account lost 10% from its best point, so the bot stopped buying."); }
        else if (!s.Is("cantrade")) Banner(Red, "Trading is switched off", "Press Stop, then Start, to switch it back on.");
        else if (s.Num("positions") > 0) Banner(Green, "In a trade", s.Is("open") ? "The bot is watching it and will sell when the rise ends." : "The gold market is closed. The bot carries on when it opens.");
        else if (!s.Is("open")) Banner(Green, "Working", "The gold market is closed. The bot carries on when it opens.");
        else if (s.Is("day")) Banner(Amber, "Resting until tomorrow", "Today’s loss limit was reached, so there are no new trades today.");
        else if (s.Is("foreign")) Banner(Amber, "Waiting", "There is a gold trade the bot did not open. It will not buy until that trade is closed.");
        else if (s.Num("need") > s.Num("equity")) Banner(Amber, "Balance too small to trade", $"A safe trade needs about {Cash(Math.Ceiling(s.Num("need") / 1000) * 1000)} right now. On the Exness website, set this demo account’s balance to 50000.");
        else Banner(Green, "Working", "Waiting for a good moment to buy gold. That comes about twice a week, so quiet days are normal.");
    }
}
