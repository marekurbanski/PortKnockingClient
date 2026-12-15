using System;
using System.Diagnostics;
using System.Drawing;
using System.Reflection;
using System.Windows.Forms;

namespace PortKnockingClient
{
    /// <summary>About window with the author and links.</summary>
    public class AboutForm : Form
    {
        public AboutForm()
        {
            Text = "About PortKnocker";
            Icon = MainForm.AppIcon;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = MinimizeBox = false;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9F);
            AutoSize = true;
            AutoSizeMode = AutoSizeMode.GrowAndShrink;
            Padding = new Padding(16);

            var version = Assembly.GetExecutingAssembly().GetName().Version;
            var panel = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, AutoSize = true, WrapContents = false };
            var icon = new PictureBox { Image = new Icon(Icon, 64, 64).ToBitmap(), SizeMode = PictureBoxSizeMode.AutoSize };
            panel.Controls.Add(icon);
            panel.Controls.Add(new Label { Text = "PortKnocker", AutoSize = true, Font = new Font("Segoe UI", 14F, FontStyle.Bold) });
            panel.Controls.Add(new Label { Text = "Version " + version.Major + "." + version.Minor, AutoSize = true, ForeColor = SystemColors.GrayText });
            panel.Controls.Add(new Label
            {
                Text = "Port knocking client for MikroTik and other routers. Sends a secret sequence of UDP packets, "
                     + "and the router opens its ports for your IP address only.",
                MaximumSize = new Size(340, 0), AutoSize = true, Margin = new Padding(3, 10, 3, 10)
            });
            panel.Controls.Add(new Label { Text = "Author: Marek", AutoSize = true });
            panel.Controls.Add(Link("E-mail: ", "marek@www2.pl", "mailto:marek@www2.pl"));
            panel.Controls.Add(Link("Updates: ", "github.com/marekurbanski/PortKnockingClient", "https://github.com/marekurbanski/PortKnockingClient"));
            var ok = new Button { Text = "OK", DialogResult = DialogResult.OK, Anchor = AnchorStyles.Right, Margin = new Padding(3, 14, 3, 3) };
            panel.Controls.Add(ok);
            AcceptButton = ok;
            Controls.Add(panel);
        }

        static Control Link(string label, string text, string url)
        {
            var l = new LinkLabel { Text = label + text, AutoSize = true };
            l.LinkArea = new LinkArea(label.Length, text.Length);
            l.LinkClicked += (s, e) => { try { Process.Start(url); } catch { } };
            return l;
        }
    }
}
