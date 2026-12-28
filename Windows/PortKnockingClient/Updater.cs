using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Reflection;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;

namespace PortKnockingClient
{
    /// <summary>A newer version published on GitHub.</summary>
    public class Release
    {
        public Version Version;
        public string Tag, Notes;
        public string Page { get { return UpdateSource.Site + "/" + UpdateSource.Repo + "/releases/tag/" + Tag; } }
    }

    /// <summary>
    /// Finds the newest GitHub release and replaces PortKnocker.exe with the one from that release
    /// (Windows/Compiled/PortKnocker.exe at the release's tag). No user interface here.
    /// </summary>
    public static class UpdateSource
    {
        public const string Repo = "marekurbanski/PortKnockingClient";
        public const string Site = "https://github.com";
        const string Api = "https://api.github.com";
        const string Raw = "https://raw.githubusercontent.com";

        [DataContract]
        class ReleaseJson
        {
            [DataMember(Name = "tag_name")] public string Tag = null;
            [DataMember(Name = "body")] public string Body = null;
        }

        public static Version Current
        {
            get { return Normalize(Assembly.GetExecutingAssembly().GetName().Version); }
        }

        /// <summary>2.1 and 2.1.0.0 are the same version.</summary>
        static Version Normalize(Version v)
        {
            return new Version(v.Major, v.Minor, Math.Max(0, v.Build), Math.Max(0, v.Revision));
        }

        /// <summary>"v2.1" -> 2.1. Null for anything that isn't a plain version number.</summary>
        public static Version ParseTag(string tag)
        {
            if (tag == null || !Regex.IsMatch(tag, @"\Av?[0-9]{1,5}(\.[0-9]{1,5}){1,3}\z")) return null;
            return Normalize(new Version(tag.TrimStart('v')));
        }

        public static string Show(Version v)
        {
            return v.Revision > 0 ? v.ToString(4) : v.Build > 0 ? v.ToString(3) : v.ToString(2);
        }

        /// <summary>The newest release, or null when this version is the newest one.</summary>
        public static Release Latest()
        {
            ReleaseJson json;
            try
            {
                using (var response = Open(Api + "/repos/" + Repo + "/releases/latest"))
                using (var stream = response.GetResponseStream())
                    json = (ReleaseJson)new DataContractJsonSerializer(typeof(ReleaseJson)).ReadObject(stream);
            }
            catch (WebException ex)
            {
                var r = ex.Response as HttpWebResponse;
                if (r != null && r.StatusCode == HttpStatusCode.NotFound) return null;      // no releases yet
                if (r != null && ((int)r.StatusCode == 403 || (int)r.StatusCode == 429))
                    throw new Exception("GitHub limits the number of checks. Try again in an hour.");
                throw;
            }
            var version = json == null ? null : ParseTag(json.Tag);
            if (version == null) throw new Exception("GitHub's answer couldn't be read.");
            if (version <= Current) return null;
            return new Release { Version = version, Tag = json.Tag, Notes = json.Body ?? "" };
        }

        /// <summary>
        /// Downloads the new exe, checks it and puts it in place of the running one. Windows lets a running
        /// exe be renamed, so the old copy becomes PortKnocker.exe.old (deleted at the next start).
        /// </summary>
        public static void Install(Release release, string exe)
        {
            string fresh = exe + ".new", old = exe + ".old";
            string source = Raw + "/" + Repo + "/" + release.Tag + "/Windows/Compiled/PortKnocker.exe";
            try
            {
                Download(source, fresh);
                CheckExe(fresh, release);
                Download(source + ".config", fresh + ".config");
                File.Delete(old);
                File.Move(exe, old);
                try { File.Move(fresh, exe); }
                catch { File.Move(old, exe); throw; }
                try { File.Copy(fresh + ".config", exe + ".config", true); } catch { }     // rarely changes
            }
            finally
            {
                try { File.Delete(fresh); File.Delete(fresh + ".config"); } catch { }
            }
        }

        public static void DeleteOldCopy(string exe)
        {
            try { File.Delete(exe + ".old"); } catch { }
        }

        static void CheckExe(string path, Release release)
        {
            AssemblyName name;
            try { name = AssemblyName.GetAssemblyName(path); }
            catch { throw new Exception("The downloaded file isn't a valid program."); }
            if (name.Name != "PortKnocker" || Normalize(name.Version) != release.Version)
                throw new Exception("The downloaded file isn't PortKnocker " + Show(release.Version) + ".");
        }

        static void Download(string url, string path)
        {
            using (var response = Open(url))
            using (var stream = response.GetResponseStream())
            using (var file = File.Create(path))
                stream.CopyTo(file);
        }

        static WebResponse Open(string url)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;     // GitHub needs at least TLS 1.2
            var request = (HttpWebRequest)WebRequest.Create(url);
            request.UserAgent = "PortKnocker";      // GitHub refuses requests without it
            request.Timeout = request.ReadWriteTimeout = 20000;
            return request.GetResponse();
        }
    }

    /// <summary>
    /// When to check and what to show. Automatic check: shortly after the start, then every hour. Until something
    /// is chosen in the window with the new version, the tray icon and "Updates" in its menu blink red. "Later" is
    /// quiet for a day, "Don't Notify Me About This Version" for good. Check Now always answers and shows such a
    /// version too.
    /// </summary>
    public class Updater
    {
        const string SettingsKey = @"Software\PortKnocker";

        readonly Func<bool> isBusy;
        readonly Action<string> restart;        // argument: the exe to start
        readonly Timer timer = new Timer { Interval = 20000 };
        DateTime lastCheck = DateTime.MinValue;
        UpdateForm form;
        Release latest;
        bool installing;
        Version remindedVersion;                        // the two dates below are about this version
        DateTime nextWindow = DateTime.MinValue;        // the window isn't opened by itself before
        DateTime quietUntil = DateTime.MinValue;        // "Later": no blinking before
        readonly Timer blinkTimer = new Timer { Interval = 700 };
        ToolStripMenuItem menuItem;                     // "Updates" in the tray menu

        /// <summary>The tray icon should be drawn again, in red when IsRed.</summary>
        public event Action Blink;
        public bool IsRed { get; private set; }

        public Updater(Func<bool> isBusy, Action<string> restart)
        {
            this.isBusy = isBusy;
            this.restart = restart;
            timer.Tick += (s, e) => { timer.Interval = 10 * 60 * 1000; AutomaticCheck(); };
            blinkTimer.Tick += (s, e) => SetRed(!IsRed);
        }

        public void Start()
        {
            UpdateSource.DeleteOldCopy(Application.ExecutablePath);
            timer.Start();
        }

        public bool AutoCheck
        {
            get { return Read("UpdateAutoCheck") != "0"; }
            set { Write("UpdateAutoCheck", value ? "1" : "0"); UpdateBlinking(); lastCheck = DateTime.MinValue; AutomaticCheck(); }
        }

        static string Skipped
        {
            get { return Read("UpdateSkippedVersion"); }
            set { Write("UpdateSkippedVersion", value); }
        }

        static string Read(string name)
        {
            using (var key = Registry.CurrentUser.OpenSubKey(SettingsKey))
                return key == null ? null : key.GetValue(name) as string;
        }

        static void Write(string name, string value)
        {
            using (var key = Registry.CurrentUser.CreateSubKey(SettingsKey)) key.SetValue(name, value);
        }

        static bool IsSkipped(Release r) { return UpdateSource.Show(r.Version) == Skipped; }

        public void AddMenuItems(ToolStripItemCollection items)
        {
            var sub = new ToolStripMenuItem("Updates");
            if (latest != null && !IsSkipped(latest) && !installing)
            {
                var release = latest;
                sub.DropDownItems.Add("Update to " + UpdateSource.Show(release.Version) + "...", null, (s, e) => Offer(release, true));
                sub.DropDownItems.Add(new ToolStripSeparator());
            }
            sub.DropDownItems.Add("Check Now", null, (s, e) => CheckNow());
            sub.DropDownItems.Add(StickyMenu.NewOption("Check Automatically", () => AutoCheck, () => AutoCheck = !AutoCheck));
            StickyMenu.Attach(sub.DropDown);
            sub.DropDownItems.Add(new ToolStripSeparator());
            sub.DropDownItems.Add(new ToolStripMenuItem("Version " + UpdateSource.Show(UpdateSource.Current)) { Enabled = false });
            var skipped = UpdateSource.ParseTag(Skipped);
            if (skipped != null && skipped > UpdateSource.Current)
                sub.DropDownItems.Add(new ToolStripMenuItem("No notifications about " + Skipped) { Enabled = false });
            items.Add(sub);
            menuItem = sub;
            if (IsRed) menuItem.ForeColor = Color.Red;
        }

        /// <summary>Blinks when a new version is waiting and nothing was chosen yet.</summary>
        void UpdateBlinking()
        {
            bool blink = AutoCheck && !installing && latest != null && !IsSkipped(latest) && DateTime.Now >= quietUntil;
            if (blink == blinkTimer.Enabled) return;
            blinkTimer.Enabled = blink;
            SetRed(blink);
        }

        void SetRed(bool red)
        {
            IsRed = red;
            if (menuItem != null && !menuItem.IsDisposed) menuItem.ForeColor = red ? Color.Red : SystemColors.MenuText;
            if (Blink != null) Blink();
        }

        async Task FindLatest()
        {
            latest = await Task.Run(() => UpdateSource.Latest());
            if (latest != null && latest.Version != remindedVersion)
            {
                remindedVersion = latest.Version;
                nextWindow = quietUntil = DateTime.MinValue;
            }
            UpdateBlinking();
        }

        /// <summary>Quiet: errors are ignored (it tries again later), a skipped version isn't shown.</summary>
        async void AutomaticCheck()
        {
            if (!AutoCheck || installing || isBusy() || DateTime.Now - lastCheck < TimeSpan.FromMinutes(58)) return;
            try { await FindLatest(); }
            catch { return; }
            if (latest != null && !IsSkipped(latest) && DateTime.Now >= nextWindow)
            {
                if (installing || isBusy()) return;       // next time
                Offer(latest, false);
            }
            lastCheck = DateTime.Now;
        }

        public async void CheckNow()
        {
            if (installing) return;
            try { await FindLatest(); }
            catch (Exception ex)
            {
                Message("Couldn't check for updates", ex.Message, MessageBoxIcon.Warning);
                return;
            }
            lastCheck = DateTime.Now;
            if (installing) return;
            if (latest == null)
                Message("PortKnocker is up to date", "Version " + UpdateSource.Show(UpdateSource.Current) + " is the newest one.", MessageBoxIcon.Information);
            else
                Offer(latest, true);
        }

        static void Message(string title, string text, MessageBoxIcon icon)
        {
            MessageBox.Show(title + ".\r\n\r\n" + text, "PortKnocker Update", MessageBoxButtons.OK, icon);
        }

        void Offer(Release release, bool byUser)
        {
            nextWindow = DateTime.Now.AddDays(1);
            if (form != null) form.Dispose();
            form = new UpdateForm(release, byUser);
            form.UpdateClicked += () => Install(release);
            form.SkipClicked += () => { Skipped = UpdateSource.Show(release.Version); UpdateBlinking(); form.Close(); };
            form.LaterClicked += () => { nextWindow = quietUntil = DateTime.Now.AddDays(1); UpdateBlinking(); form.Close(); };
            form.Show();
            if (byUser) form.Activate();
        }

        async void Install(Release release)
        {
            installing = true;
            Skipped = "";
            UpdateBlinking();
            form.ShowProgress();
            string exe = Application.ExecutablePath;
            try
            {
                await Task.Run(() => UpdateSource.Install(release, exe));
            }
            catch (Exception ex)
            {
                installing = false;
                UpdateBlinking();
                form.Close();
                string hint = ex is UnauthorizedAccessException
                    ? "\r\n\r\nPortKnocker can't write to its own folder. Move it to another folder, or download the new version by hand." : "";
                if (MessageBox.Show("The update didn't work.\r\n\r\n" + ex.Message + hint + "\r\n\r\nOpen the download page?",
                        "PortKnocker Update", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) == DialogResult.Yes)
                    try { Process.Start(release.Page); } catch { }
                return;
            }
            form.Close();
            restart(exe);
        }
    }

    /// <summary>"PortKnocker x.y is available": Update / Later / Don't Notify Me About This Version.</summary>
    class UpdateForm : Form
    {
        public event Action UpdateClicked, SkipClicked, LaterClicked;
        readonly bool takeFocus;
        readonly FlowLayoutPanel buttons = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, AutoSize = true, Dock = DockStyle.Fill };
        readonly ProgressBar progress = new ProgressBar { Style = ProgressBarStyle.Marquee, Dock = DockStyle.Fill, Visible = false };
        readonly Label text = new Label { AutoSize = true, MaximumSize = new Size(400, 0), Margin = new Padding(3, 6, 3, 8) };

        public UpdateForm(Release release, bool takeFocus)
        {
            this.takeFocus = takeFocus;
            Text = "PortKnocker Update";
            Icon = MainForm.AppIcon;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9F);
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Padding = new Padding(14);

            string version = UpdateSource.Show(release.Version);
            text.Text = "You have version " + UpdateSource.Show(UpdateSource.Current)
                + ". The new one is downloaded from GitHub and PortKnocker restarts. Your connections stay.";
            var panel = new TableLayoutPanel { AutoSize = true, ColumnCount = 1 };
            panel.Controls.Add(new Label { Text = "PortKnocker " + version + " is available", AutoSize = true, Font = new Font("Segoe UI", 11F, FontStyle.Bold) });
            panel.Controls.Add(text);
            string notes = PlainText(release.Notes);
            if (notes.Length > 0)
                panel.Controls.Add(new TextBox
                {
                    Text = notes.Replace("\n", "\r\n"), Multiline = true, ReadOnly = true, TabStop = false,
                    ScrollBars = ScrollBars.Vertical, Size = new Size(400, 130)
                });
            panel.Controls.Add(progress);

            var update = new Button { Text = "Update", AutoSize = true };
            update.Click += (s, e) => UpdateClicked();
            var skip = new Button { Text = "Don't Notify Me About This Version", AutoSize = true };
            skip.Click += (s, e) => SkipClicked();
            var later = new Button { Text = "Later", AutoSize = true };
            later.Click += (s, e) => LaterClicked();
            buttons.Controls.AddRange(new Control[] { update, later, skip });
            panel.Controls.Add(buttons);
            if (takeFocus) AcceptButton = update;
            Controls.Add(panel);
        }

        /// <summary>Release notes are Markdown: shown as plain text, with every point as one paragraph.</summary>
        public static string PlainText(string markdown)
        {
            string text = markdown.Replace("\r\n", "\n");
            text = Regex.Replace(text, @"(?m)^#+ +|\*\*|`", "");                       // headings, bold, code
            text = Regex.Replace(text, @"\*(\w[^*\n]*(\n[^*\n]+)?)\*", "$1");         // italics
            text = Regex.Replace(text, @"(?<=\S)\n +(?=[^\s\-*])", " ");               // a point continued in the next line
            return Regex.Replace(text, @"(?m)^[-*] +", "\u2022 ").Trim();
        }

        public void ShowProgress()
        {
            buttons.Visible = false;
            progress.Visible = true;
            ControlBox = false;
            text.Text = "Downloading... PortKnocker will restart by itself.";
        }

        /// <summary>After an automatic check the window is on top, but doesn't take the keyboard focus.</summary>
        protected override bool ShowWithoutActivation { get { return !takeFocus; } }

        protected override CreateParams CreateParams
        {
            get
            {
                var p = base.CreateParams;
                p.ExStyle |= 0x8;       // WS_EX_TOPMOST
                return p;
            }
        }
    }
}
