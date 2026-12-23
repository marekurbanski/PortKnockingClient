using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace PortKnockingClient
{
    /// <summary>
    /// Main window (list of connections + editor + log) and the tray icon.
    /// Closing the window keeps PortKnocker running in the tray; Exit is in the tray menu.
    /// </summary>
    public class MainForm : Form
    {
        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string RunValue = "PortKnocker";

        readonly ListBox list = new ListBox();
        readonly TextBox nameBox = new TextBox();
        readonly TextBox hostBox = new TextBox();
        readonly NumericUpDown delayBox = new NumericUpDown();
        readonly TextBox sequenceBox = new TextBox();
        readonly TextBox logBox = new TextBox();
        readonly Button knockButton = new Button();
        readonly NotifyIcon tray = new NotifyIcon();
        readonly ContextMenuStrip trayMenu = new ContextMenuStrip();

        readonly Updater updater;
        Connection current;           // connection shown in the editor (null = new)
        bool knocking, exiting, trayHintShown;

        public MainForm(bool startInTray, bool justUpdated = false)
        {
            updater = new Updater(() => knocking, RestartUpdated);
            Text = "PortKnocker";
            Icon = AppIcon;
            ClientSize = new Size(760, 500);
            MinimumSize = new Size(620, 420);
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9F);

            BuildMenu();
            BuildLayout();
            BuildTray();
            ReloadList(null);
            if (list.Items.Count > 0) list.SelectedIndex = 0; else ShowConnection(null);

            Icon normal = tray.Icon, red = RedIcon(normal);
            updater.Blink += () => tray.Icon = updater.IsRed ? red : normal;
            updater.Start();
            if (justUpdated)
                Load += (s, e) => BeginInvoke(new Action(() => tray.ShowBalloonTip(5000, "PortKnocker was updated",
                    "You have version " + UpdateSource.Show(UpdateSource.Current) + " now.", ToolTipIcon.Info)));

            if (startInTray)
            {
                WindowState = FormWindowState.Minimized;
                ShowInTaskbar = false;
                Load += (s, e) => { Hide(); WindowState = FormWindowState.Normal; ShowInTaskbar = true; };
            }
        }

        public static Icon AppIcon
        {
            get
            {
                // The .ico (16-256 px) is embedded in the exe, so the tray and About get sharp sizes.
                try
                {
                    using (var s = typeof(MainForm).Assembly.GetManifestResourceStream("PortKnocker.ico"))
                        if (s != null) return new Icon(s);
                }
                catch { }
                try { return Icon.ExtractAssociatedIcon(Application.ExecutablePath); }
                catch { return SystemIcons.Application; }
            }
        }

        /// <summary>The same icon in red: blinks in the tray when an update is waiting.</summary>
        public static Icon RedIcon(Icon icon)
        {
            try
            {
                using (var source = new Icon(icon, 32, 32).ToBitmap())
                using (var red = new Bitmap(source.Width, source.Height))
                {
                    for (int y = 0; y < source.Height; y++)
                        for (int x = 0; x < source.Width; x++)
                        {
                            // Darker parts stay darker, so the shape is still visible.
                            Color c = source.GetPixel(x, y);
                            int light = (int)(c.GetBrightness() * 160);
                            red.SetPixel(x, y, Color.FromArgb(c.A, 225, light, light));
                        }
                    return Icon.FromHandle(red.GetHicon());
                }
            }
            catch { return SystemIcons.Warning; }
        }

        // ---- UI -------------------------------------------------------------------------------

        void BuildMenu()
        {
            var menu = new MenuStrip();
            var file = new ToolStripMenuItem("&File");
            file.DropDownItems.Add(new ToolStripMenuItem("&New Connection", null, (s, e) => NewConnection(), Keys.Control | Keys.N));
            file.DropDownItems.Add("&Import Connection File...", null, (s, e) => ImportFile());
            file.DropDownItems.Add("&Open Connections Folder", null, (s, e) => OpenFolder());
            file.DropDownItems.Add(new ToolStripSeparator());
            file.DropDownItems.Add("E&xit", null, (s, e) => ExitApp());
            var help = new ToolStripMenuItem("&Help");
            help.DropDownItems.Add("&How to Use", null, (s, e) => ShowHelp());
            help.DropDownItems.Add("Check for &Updates...", null, (s, e) => updater.CheckNow());
            help.DropDownItems.Add("&About PortKnocker", null, (s, e) => new AboutForm().ShowDialog(this));
            menu.Items.Add(file);
            menu.Items.Add(help);
            MainMenuStrip = menu;
            Controls.Add(menu);
        }

        void BuildLayout()
        {
            var split = new SplitContainer { Dock = DockStyle.Fill, FixedPanel = FixedPanel.Panel1 };
            var outer = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Horizontal, FixedPanel = FixedPanel.Panel2 };

            // Left: connections
            var left = new TableLayoutPanel { Dock = DockStyle.Fill, RowCount = 3, ColumnCount = 1, Padding = new Padding(8) };
            left.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            left.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            left.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            left.Controls.Add(new Label { Text = "Connections", AutoSize = true, Font = new Font(Font, FontStyle.Bold) }, 0, 0);
            list.Dock = DockStyle.Fill;
            list.IntegralHeight = false;
            list.SelectedIndexChanged += (s, e) => { if (list.SelectedItem != null) ShowConnection((Connection)list.SelectedItem); };
            list.DoubleClick += (s, e) => KnockCurrent();
            left.Controls.Add(list, 0, 1);
            var newButton = new Button { Text = "New", AutoSize = true };
            newButton.Click += (s, e) => NewConnection();
            left.Controls.Add(newButton, 0, 2);
            split.Panel1.Controls.Add(left);

            // Right: editor
            var right = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 6, Padding = new Padding(8) };
            right.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            right.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 4; i++) right.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            right.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            right.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            nameBox.Dock = DockStyle.Fill;
            hostBox.Dock = DockStyle.Fill;
            delayBox.Minimum = 0; delayBox.Maximum = 60000; delayBox.Increment = 100; delayBox.Width = 90; delayBox.Value = 500;
            AddRow(right, 0, "Name:", nameBox);
            AddRow(right, 1, "Host:", hostBox);
            AddRow(right, 2, "Delay (ms):", delayBox);
            var seqLabel = new Label { Text = "Knock sequence - one UDP packet per line: port,text   (e.g. 41234,K)", AutoSize = true, Margin = new Padding(3, 8, 3, 3) };
            right.Controls.Add(seqLabel, 0, 3);
            right.SetColumnSpan(seqLabel, 2);
            sequenceBox.Multiline = true;
            sequenceBox.ScrollBars = ScrollBars.Vertical;
            sequenceBox.AcceptsReturn = true;
            sequenceBox.Font = new Font("Consolas", 10F);
            sequenceBox.Dock = DockStyle.Fill;
            right.Controls.Add(sequenceBox, 0, 4);
            right.SetColumnSpan(sequenceBox, 2);

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, FlowDirection = FlowDirection.RightToLeft };
            knockButton.Text = "Knock";
            knockButton.Font = new Font(Font, FontStyle.Bold);
            knockButton.AutoSize = true;
            knockButton.Click += (s, e) => KnockCurrent();
            var save = new Button { Text = "Save", AutoSize = true };
            save.Click += (s, e) => SaveCurrent();
            var delete = new Button { Text = "Delete", AutoSize = true };
            delete.Click += (s, e) => DeleteCurrent();
            buttons.Controls.AddRange(new Control[] { knockButton, save, delete });
            right.Controls.Add(buttons, 0, 5);
            right.SetColumnSpan(buttons, 2);
            split.Panel2.Controls.Add(right);

            // Bottom: log
            logBox.Multiline = true;
            logBox.ReadOnly = true;
            logBox.ScrollBars = ScrollBars.Vertical;
            logBox.Dock = DockStyle.Fill;
            logBox.Font = new Font("Consolas", 9F);
            outer.Panel1.Controls.Add(split);
            outer.Panel2.Controls.Add(logBox);

            Controls.Add(outer);
            outer.BringToFront();
            Shown += (s, e) =>
            {
                split.SplitterDistance = 200;
                outer.SplitterDistance = Math.Max(200, outer.Height - 120);
            };
            AcceptButton = null;
        }

        static void AddRow(TableLayoutPanel t, int row, string label, Control c)
        {
            t.Controls.Add(new Label { Text = label, AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(3, 6, 3, 3) }, 0, row);
            t.Controls.Add(c, 1, row);
        }

        void BuildTray()
        {
            tray.Icon = AppIcon;
            tray.Text = "PortKnocker";
            tray.ContextMenuStrip = trayMenu;
            tray.Visible = true;
            tray.DoubleClick += (s, e) => ShowWindow();
            trayMenu.Opening += (s, e) => RebuildTrayMenu();
            RebuildTrayMenu();
        }

        void RebuildTrayMenu()
        {
            trayMenu.Items.Clear();
            var connections = ConnectionStore.Load();
            if (connections.Count == 0)
                trayMenu.Items.Add(new ToolStripMenuItem("No connections yet") { Enabled = false });
            foreach (var c in connections)
            {
                var conn = c;
                var item = new ToolStripMenuItem(conn.Name, null, (s, e) => Knock(conn)) { Enabled = !knocking };
                item.ToolTipText = "Knock on " + conn.Host + ": " + conn.PacketCount + " UDP packets";
                trayMenu.Items.Add(item);
            }
            trayMenu.Items.Add(new ToolStripSeparator());
            trayMenu.Items.Add("Open PortKnocker", null, (s, e) => ShowWindow()).Font = new Font(trayMenu.Font, FontStyle.Bold);
            trayMenu.Items.Add("New Connection...", null, (s, e) => { ShowWindow(); NewConnection(); });
            var autostart = new ToolStripMenuItem("Start with Windows", null, (s, e) => ToggleAutostart()) { Checked = AutostartEnabled };
            trayMenu.Items.Add(autostart);
            updater.AddMenuItems(trayMenu.Items);
            trayMenu.Items.Add("About PortKnocker", null, (s, e) => new AboutForm().ShowDialog());
            trayMenu.Items.Add("Exit", null, (s, e) => ExitApp());
        }

        // ---- Connections ------------------------------------------------------------------------

        void ReloadList(string selectPath)
        {
            var errors = new List<string>();
            var connections = ConnectionStore.Load(errors);
            list.BeginUpdate();
            list.Items.Clear();
            foreach (var c in connections) list.Items.Add(c);
            list.EndUpdate();
            foreach (var err in errors) Log("Can't read " + err);
            if (selectPath != null)
            {
                for (int i = 0; i < list.Items.Count; i++)
                    if (string.Equals(((Connection)list.Items[i]).FilePath, selectPath, StringComparison.OrdinalIgnoreCase))
                        list.SelectedIndex = i;
            }
        }

        void ShowConnection(Connection c)
        {
            current = c;
            nameBox.Text = c == null ? "" : c.Name;
            hostBox.Text = c == null ? "" : c.Host;
            delayBox.Value = c == null ? 500 : Math.Min(60000, Math.Max(0, c.DelayMs));
            sequenceBox.Text = c == null ? "" : c.SequenceText.Replace("\n", "\r\n").Replace("\r\r\n", "\r\n");
        }

        void NewConnection()
        {
            list.ClearSelected();
            ShowConnection(null);
            nameBox.Focus();
        }

        /// <summary>Connection from the editor fields (not saved yet).</summary>
        Connection FromEditor()
        {
            string name = nameBox.Text.Trim(), host = hostBox.Text.Trim();
            if (name.Length == 0) throw new FormatException("Enter a name for this connection.");
            if (host.Length == 0) throw new FormatException("Enter the router's address (IP or host name).");
            string text = "name = " + name + "\nhost = " + host + "\ndelay = " + (int)delayBox.Value + "\n" + sequenceBox.Text;
            try
            {
                var c = Connection.Parse(text, name);
                c.FilePath = current == null ? null : current.FilePath;
                if (current != null) c.MacLines = current.MacLines;
                return c;
            }
            catch (FormatException ex)
            {
                // Line numbers: the 3 settings lines come first.
                var m = System.Text.RegularExpressions.Regex.Match(ex.Message, @"^Line (\d+): (.*)$");
                if (m.Success && int.Parse(m.Groups[1].Value) > 3)
                    throw new FormatException("Sequence line " + (int.Parse(m.Groups[1].Value) - 3) + ": " + m.Groups[2].Value);
                throw;
            }
        }

        void SaveCurrent()
        {
            try
            {
                var c = FromEditor();
                string path = ConnectionStore.Save(c);
                ReloadList(path);
                Log("Saved " + c.Name + " (" + path + ")");
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Can't save this connection", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        void DeleteCurrent()
        {
            if (current == null || current.FilePath == null) { NewConnection(); return; }
            if (MessageBox.Show(this, "Delete " + current.Name + "?\n\nThe file will be moved to the Recycle Bin.", "PortKnocker",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes)
                return;
            try
            {
                ConnectionStore.Delete(current);
                Log("Deleted " + current.Name);
                ReloadList(null);
                if (list.Items.Count > 0) list.SelectedIndex = 0; else ShowConnection(null);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Can't delete", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        void ImportFile()
        {
            using (var dialog = new OpenFileDialog())
            {
                dialog.Filter = "Knock files (*.knock)|*.knock|All files (*.*)|*.*";
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    var c = Connection.Parse(File.ReadAllText(dialog.FileName, Encoding.UTF8), Path.GetFileNameWithoutExtension(dialog.FileName));
                    string path = ConnectionStore.Save(c);
                    ReloadList(path);
                    Log("Imported " + dialog.FileName + " as " + c.Name);
                }
                catch (Exception ex)
                {
                    MessageBox.Show(this, ex.Message, "Can't import this file", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }
        }

        void OpenFolder()
        {
            Directory.CreateDirectory(ConnectionStore.Folder);
            Process.Start("explorer.exe", "\"" + ConnectionStore.Folder + "\"");
        }

        // ---- Knocking ---------------------------------------------------------------------------

        void KnockCurrent()
        {
            try { Knock(FromEditor()); }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Can't knock", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        void Knock(Connection conn)
        {
            if (knocking) return;
            knocking = true;
            knockButton.Enabled = false;
            Log("Knocking on " + conn.Name + " (" + conn.Host + ")...");
            var started = DateTime.Now;

            ThreadPool.QueueUserWorkItem(_ =>
            {
                Exception error = null;
                try { Knocker.Run(conn, line => BeginInvoke(new Action(() => Log("  " + line)))); }
                catch (Exception ex) { error = ex; }

                BeginInvoke(new Action(() =>
                {
                    knocking = false;
                    knockButton.Enabled = true;
                    if (error == null)
                    {
                        double s = (DateTime.Now - started).TotalSeconds;
                        Log("Done - " + conn.PacketCount + " packets sent. You can connect now.");
                        tray.ShowBalloonTip(4000, conn.Name + ": knock sent",
                            conn.PacketCount + " UDP packets to " + conn.Host + " in " + s.ToString("0.0") + " s - you can connect now.",
                            ToolTipIcon.Info);
                    }
                    else
                    {
                        Log("ERROR: " + error.Message);
                        tray.ShowBalloonTip(6000, conn.Name + ": knock failed", error.Message, ToolTipIcon.Error);
                    }
                }));
            });
        }

        void Log(string text)
        {
            logBox.AppendText(DateTime.Now.ToString("HH:mm:ss") + "  " + text + "\r\n");
        }

        // ---- Window / tray / autostart ----------------------------------------------------------

        void ShowWindow()
        {
            Show();
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Activate();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (!exiting && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                if (!trayHintShown)
                {
                    trayHintShown = true;
                    tray.ShowBalloonTip(3000, "PortKnocker is still running",
                        "Right-click the tray icon to knock, or choose Exit to close it.", ToolTipIcon.Info);
                }
                return;
            }
            tray.Visible = false;
            base.OnFormClosing(e);
        }

        void ExitApp()
        {
            exiting = true;
            tray.Visible = false;
            Application.Exit();
        }

        /// <summary>Starts the new exe (it waits until this copy is closed) and exits.</summary>
        void RestartUpdated(string exe)
        {
            Process.Start(exe, Visible ? "--updated" : "--updated --tray");
            ExitApp();
        }

        static bool AutostartEnabled
        {
            get
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKey))
                    return key != null && key.GetValue(RunValue) != null;
            }
        }

        void ToggleAutostart()
        {
            using (var key = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                if (key.GetValue(RunValue) != null)
                    key.DeleteValue(RunValue, false);
                else
                    key.SetValue(RunValue, "\"" + Application.ExecutablePath + "\" --tray");
            }
        }

        void ShowHelp()
        {
            MessageBox.Show(this,
                "Each connection is a list of UDP packets sent to your router, in order:\r\n\r\n"
                + "   port,text        e.g.  41234,K\r\n\r\n"
                + "The router (e.g. MikroTik) watches for this exact sequence and then opens the protected ports "
                + "(SSH, Winbox, VPN...) for your IP address only. Generate matching MikroTik rules with "
                + "Tools\\mikrotik_rules.py.\r\n\r\n"
                + "Knock: select a connection and click Knock, or right-click the tray icon and pick it.\r\n"
                + "Delay: pause between packets in milliseconds.\r\n\r\n"
                + "Older formats work too:\r\n"
                + "   host,port,text          (Bash client)\r\n"
                + "   host;port;count;delay   (PortKnocker 1.0 - sends \".\" count times)\r\n\r\n"
                + "Connections are saved in:\r\n" + ConnectionStore.Folder + "\r\n\r\n"
                + "Command line:  PortKnocker.exe --knock <name or file>",
                "How to use PortKnocker", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }
}
