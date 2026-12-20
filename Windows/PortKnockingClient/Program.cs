using System;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace PortKnockingClient
{
    static class Program
    {
        /// <summary>
        ///   PortKnocker.exe                     window + tray icon
        ///   PortKnocker.exe --tray              start hidden in the tray (used by "Start with Windows")
        ///   PortKnocker.exe --knock &lt;name|file&gt;  knock, show a notification and exit (for desktop shortcuts)
        /// </summary>
        [STAThread]
        static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            if (args.Length >= 1 && args[0] == "--knock")
                return KnockAndExit(args.Length >= 2 ? string.Join(" ", args.Skip(1)) : "");

            bool first;
            bool updated = args.Contains("--updated");      // started by the updater: the old copy is just closing
            using (var mutex = new Mutex(true, "PortKnocker-" + Environment.UserName, out first))
            {
                if (!first && updated)
                {
                    try { first = mutex.WaitOne(15000); }
                    catch (AbandonedMutexException) { first = true; }
                }
                if (!first)
                {
                    MessageBox.Show("PortKnocker is already running - look for its icon in the tray "
                                  + "(next to the clock).", "PortKnocker");
                    return 0;
                }
                Application.Run(new MainForm(args.Contains("--tray"), updated));
            }
            return 0;
        }

        static int KnockAndExit(string target)
        {
            Connection conn;
            try { conn = ConnectionStore.Find(target); }
            catch (Exception ex)
            {
                MessageBox.Show(ex.Message, "PortKnocker", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }
            if (conn == null)
            {
                MessageBox.Show("No connection named '" + target + "'.", "PortKnocker", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }

            using (var tray = new NotifyIcon { Icon = MainForm.AppIcon, Text = "PortKnocker", Visible = true })
            {
                try
                {
                    Knocker.Run(conn, null);
                    tray.ShowBalloonTip(3000, conn.Name + ": knock sent",
                        conn.PacketCount + " UDP packets to " + conn.Host + " - you can connect now.", ToolTipIcon.Info);
                }
                catch (Exception ex)
                {
                    tray.Visible = false;
                    MessageBox.Show(ex.Message, conn.Name + ": knock failed", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return 1;
                }
                // keep the notification visible for a moment
                var until = DateTime.Now.AddSeconds(3);
                while (DateTime.Now < until) { Application.DoEvents(); Thread.Sleep(50); }
                tray.Visible = false;
            }
            return 0;
        }
    }
}
