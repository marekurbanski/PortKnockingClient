using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

namespace PortKnockingClient
{
    /// <summary>Sends the UDP packets of a connection, one by one, with a pause between them.</summary>
    public static class Knocker
    {
        /// <summary>Blocking - run it off the UI thread. log gets a line for every packet.</summary>
        public static void Run(Connection conn, Action<string> log)
        {
            var resolved = new Dictionary<string, IPAddress>(StringComparer.OrdinalIgnoreCase);
            int total = conn.PacketCount, sent = 0;

            foreach (var k in conn.Knocks)
            {
                string host = string.IsNullOrEmpty(k.Host) ? conn.Host : k.Host;
                IPAddress ip;
                if (!resolved.TryGetValue(host, out ip))
                {
                    ip = Resolve(host);
                    resolved[host] = ip;
                }
                byte[] payload = Encoding.UTF8.GetBytes(k.Text);

                for (int i = 0; i < k.Count; i++)
                {
                    using (var client = new UdpClient(ip.AddressFamily))
                        client.Send(payload, payload.Length, new IPEndPoint(ip, k.Port));
                    sent++;
                    if (log != null) log(sent + "/" + total + "  '" + k.Text + "' -> " + host + ":" + k.Port);
                    if (sent < total)
                        Thread.Sleep(k.DelayMs >= 0 ? k.DelayMs : conn.DelayMs);
                }
            }
        }

        static IPAddress Resolve(string host)
        {
            IPAddress ip;
            if (IPAddress.TryParse(host, out ip)) return ip;
            try
            {
                var all = Dns.GetHostAddresses(host);
                var v4 = all.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork);
                if (v4 != null) return v4;
                if (all.Length > 0) return all[0];
            }
            catch (SocketException) { }
            throw new Exception("Can't find the address of '" + host + "'");
        }
    }
}
