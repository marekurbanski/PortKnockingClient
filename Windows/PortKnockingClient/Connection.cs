using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace PortKnockingClient
{
    /// <summary>One UDP packet of a knock sequence.</summary>
    public class Knock
    {
        public string Host;     // null = use the connection's host
        public int Port;
        public string Text;     // payload, e.g. a single letter
        public int Count = 1;   // older format only: how many times to send it
        public int DelayMs = -1; // older format only: pause after each packet (-1 = connection delay)
    }

    /// <summary>
    /// A saved connection (one .knock file). Format shared with the macOS and Bash clients:
    ///
    ///   name  = Office router
    ///   host  = 203.0.113.10
    ///   delay = 500
    ///   # port,text - one UDP packet per line, sent in this order
    ///   41234,K
    ///   52011,n
    ///
    /// The settings in MacSettings (VPN after the knock, its routing, keeping the connection alive) are used only by the
    /// macOS app. They are kept as they are, so editing the file on Windows doesn't lose them.
    ///
    /// Also accepted: "host,port,text" lines (Bash client) and the 1.0 format
    /// "host;port;count;delay" (sends "." count times).
    /// </summary>
    public class Connection
    {
        public const string Extension = ".knock";

        public string Name = "";
        public string Host = "";
        public int DelayMs = 500;
        static readonly string[] MacSettings = { "vpn", "vpn_delay", "check_host", "ping_every", "reconnect_after", "direct_ok",
                                                "routing", "route" };
        public List<string> MacLines = new List<string>();      // "key = value"
        public List<Knock> Knocks = new List<Knock>();
        public string FilePath;

        public int PacketCount { get { return Knocks.Sum(k => k.Count); } }

        public static Connection Parse(string text, string defaultName)
        {
            var conn = new Connection { Name = defaultName };
            var lines = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                int lineNo = i + 1;
                string line = lines[i].Trim();
                if (line.Length == 0 || line.StartsWith("#") || line.StartsWith("//")) continue;

                int eq = line.IndexOf('=');
                // "key = value" (and not a knock line that happens to contain '=' in its text)
                if (eq > 0 && line.Substring(0, eq).IndexOfAny(new[] { ',', ';' }) < 0)
                {
                    string key = line.Substring(0, eq).Trim().ToLowerInvariant();
                    string value = line.Substring(eq + 1).Trim();
                    switch (key)
                    {
                        case "name": conn.Name = value; break;
                        case "host": conn.Host = value; break;
                        case "delay":
                            int ms;
                            if (!int.TryParse(value, out ms) || ms < 0 || ms > 60000)
                                throw new FormatException("Line " + lineNo + ": delay must be 0-60000 (milliseconds)");
                            conn.DelayMs = ms;
                            break;
                        default:
                            if (MacSettings.Contains(key)) { conn.MacLines.Add(key + " = " + value); break; }
                            throw new FormatException("Line " + lineNo + ": unknown setting '" + key + "'");
                    }
                    continue;
                }

                if (line.Contains(";"))
                {
                    // 1.0 format: host;port;count;delay
                    var p = line.Split(';');
                    if (p.Length < 2)
                        throw new FormatException("Line " + lineNo + ": expected host;port;count;delay");
                    var k = new Knock { Host = p[0].Trim(), Port = ParsePort(p[1], lineNo), Text = "." };
                    if (p.Length > 2 && p[2].Trim().Length > 0) k.Count = ParseInt(p[2], 1, 100, "count", lineNo);
                    if (p.Length > 3 && p[3].Trim().Length > 0) k.DelayMs = ParseInt(p[3], 0, 60000, "delay", lineNo);
                    conn.Knocks.Add(k);
                    continue;
                }

                var parts = line.Split(new[] { ',' }, 3);
                Knock knock;
                if (parts.Length == 2)
                    knock = new Knock { Port = ParsePort(parts[0], lineNo), Text = parts[1] };
                else if (parts.Length == 3)
                {
                    string h = parts[0].Trim();
                    knock = new Knock { Host = h.Length > 0 ? h : null, Port = ParsePort(parts[1], lineNo), Text = parts[2] };
                }
                else
                    throw new FormatException("Line " + lineNo + ": expected 'port,text' (e.g. 41234,K)");
                if (knock.Text.Length == 0)
                    throw new FormatException("Line " + lineNo + ": text to send is empty");
                conn.Knocks.Add(knock);
            }

            if (conn.Knocks.Count == 0)
                throw new FormatException("No knocks - add at least one 'port,text' line");
            if (conn.Host.Length == 0)
            {
                var withHost = conn.Knocks.FirstOrDefault(k => !string.IsNullOrEmpty(k.Host));
                if (withHost == null || conn.Knocks.Any(k => string.IsNullOrEmpty(k.Host)))
                    throw new FormatException("No host - add 'host = <router address>'");
                conn.Host = withHost.Host;
            }
            return conn;
        }

        static int ParsePort(string s, int line)
        {
            int p;
            if (!int.TryParse(s.Trim(), out p) || p < 1 || p > 65535)
                throw new FormatException("Line " + line + ": '" + s.Trim() + "' is not a port number (1-65535)");
            return p;
        }

        static int ParseInt(string s, int min, int max, string what, int line)
        {
            int v;
            if (!int.TryParse(s.Trim(), out v) || v < min || v > max)
                throw new FormatException("Line " + line + ": " + what + " must be " + min + "-" + max);
            return v;
        }

        /// <summary>Knock lines as shown in the editor.</summary>
        public string SequenceText
        {
            get
            {
                var sb = new StringBuilder();
                foreach (var k in Knocks)
                {
                    if (k.Count != 1 || k.DelayMs >= 0)
                        sb.AppendLine((k.Host ?? Host) + ";" + k.Port + ";" + k.Count + (k.DelayMs >= 0 ? ";" + k.DelayMs : ""));
                    else if (!string.IsNullOrEmpty(k.Host) && k.Host != Host)
                        sb.AppendLine(k.Host + "," + k.Port + "," + k.Text);
                    else
                        sb.AppendLine(k.Port + "," + k.Text);
                }
                return sb.ToString().TrimEnd();
            }
        }

        public string FileText
        {
            get
            {
                return "# PortKnocker connection\r\n"
                     + "name  = " + Name + "\r\n"
                     + "host  = " + Host + "\r\n"
                     + "delay = " + DelayMs + "\r\n"
                     + string.Concat(MacLines.Select(l => l + "\r\n"))
                     + "# port,text - one UDP packet per line, sent in this order\r\n"
                     + SequenceText.Replace("\r\n", "\n").Replace("\n", "\r\n") + "\r\n";
            }
        }

        public override string ToString() { return Name; }
    }

    /// <summary>
    /// The folder with the .knock files: the .config folder of the Windows part of the project
    /// (Windows\.config when the program runs from Windows\Compiled), otherwise .config next to
    /// PortKnocker.exe. PORTKNOCKER_DIR overrides it. If that folder can't be written
    /// (e.g. Program Files), %APPDATA%\PortKnocker is used.
    /// </summary>
    public static class ConnectionStore
    {
        static string folder;

        public static string Folder
        {
            get
            {
                if (folder == null) folder = FindFolder();
                return folder;
            }
        }

        static string FindFolder()
        {
            string env = Environment.GetEnvironmentVariable("PORTKNOCKER_DIR");
            if (!string.IsNullOrWhiteSpace(env)) return env.Trim();

            string exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\', '/');
            string baseDir = string.Equals(Path.GetFileName(exeDir), "Compiled", StringComparison.OrdinalIgnoreCase)
                ? Path.GetDirectoryName(exeDir) : exeDir;
            string local = Path.Combine(baseDir, ".config");
            if (IsWritable(local)) return local;

            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "PortKnocker");
        }

        static bool IsWritable(string dir)
        {
            try
            {
                Directory.CreateDirectory(dir);
                string probe = Path.Combine(dir, ".write-test-" + Guid.NewGuid().ToString("N"));
                File.WriteAllText(probe, "");
                File.Delete(probe);
                return true;
            }
            catch
            {
                return false;
            }
        }

        public static List<Connection> Load(List<string> errors = null)
        {
            Directory.CreateDirectory(Folder);
            var list = new List<Connection>();
            foreach (var file in Directory.GetFiles(Folder, "*" + Connection.Extension))
            {
                try
                {
                    var c = Connection.Parse(File.ReadAllText(file, Encoding.UTF8), Path.GetFileNameWithoutExtension(file));
                    c.FilePath = file;
                    list.Add(c);
                }
                catch (Exception ex)
                {
                    if (errors != null) errors.Add(Path.GetFileName(file) + ": " + ex.Message);
                }
            }
            return list.OrderBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        }

        public static Connection Find(string nameOrFile)
        {
            var match = Load().FirstOrDefault(c => string.Equals(c.Name, nameOrFile, StringComparison.CurrentCultureIgnoreCase)
                || string.Equals(Path.GetFileNameWithoutExtension(c.FilePath), nameOrFile, StringComparison.CurrentCultureIgnoreCase));
            if (match != null) return match;
            if (File.Exists(nameOrFile))
                return Connection.Parse(File.ReadAllText(nameOrFile, Encoding.UTF8), Path.GetFileNameWithoutExtension(nameOrFile));
            return null;
        }

        /// <summary>Saves the connection; a new or renamed one gets a file named after it.</summary>
        public static string Save(Connection conn)
        {
            Directory.CreateDirectory(Folder);
            string wanted = Path.Combine(Folder, FileName(conn.Name));
            string target = conn.FilePath;
            if (target == null || !string.Equals(Path.GetFileName(target), Path.GetFileName(wanted), StringComparison.OrdinalIgnoreCase))
            {
                string old = target;
                target = Unique(wanted);
                File.WriteAllText(target, conn.FileText, new UTF8Encoding(false));
                if (old != null && File.Exists(old)) File.Delete(old);
            }
            else
                File.WriteAllText(target, conn.FileText, new UTF8Encoding(false));
            conn.FilePath = target;
            return target;
        }

        public static void Delete(Connection conn)
        {
            if (conn.FilePath != null && File.Exists(conn.FilePath))
                Microsoft.VisualBasic.FileIO.FileSystem.DeleteFile(conn.FilePath,
                    Microsoft.VisualBasic.FileIO.UIOption.OnlyErrorDialogs,
                    Microsoft.VisualBasic.FileIO.RecycleOption.SendToRecycleBin);
        }

        public static string FileName(string name)
        {
            var sb = new StringBuilder();
            foreach (char ch in name)
                sb.Append(Path.GetInvalidFileNameChars().Contains(ch) ? '_' : ch);
            string safe = sb.ToString().Trim(' ', '.');
            return (safe.Length == 0 ? "connection" : safe) + Connection.Extension;
        }

        static string Unique(string path)
        {
            string dir = Path.GetDirectoryName(path), name = Path.GetFileNameWithoutExtension(path);
            string candidate = path;
            for (int n = 2; File.Exists(candidate); n++)
                candidate = Path.Combine(dir, name + " " + n + Connection.Extension);
            return candidate;
        }
    }
}
