using System;
using System.Drawing;
using System.Windows.Forms;

namespace PortKnockingClient
{
    /// <summary>
    /// Menu options that leave the menu open when they are clicked, so several of them can be changed one after
    /// another. After a change the menu closes by itself when the mouse isn't moved for 10 seconds.
    /// </summary>
    static class StickyMenu
    {
        const int CloseAfterMs = 10000;
        static readonly Timer timer = new Timer { Interval = 500 };
        static ToolStripDropDown open;      // the main menu, not its submenu
        static Point mouse;
        static int lastMove;

        static StickyMenu()
        {
            timer.Tick += (s, e) => CloseWhenIdle();
        }

        sealed class Option : ToolStripMenuItem
        {
            public Option(string text) : base(text) { }
        }

        /// <summary>A checked option. The check mark is read again after every change.</summary>
        public static ToolStripMenuItem NewOption(string text, Func<bool> isOn, Action change)
        {
            var item = new Option(text) { Checked = isOn() };
            item.Click += (s, e) =>
            {
                change();
                item.Checked = isOn();
                KeepOpen(item);
            };
            return item;
        }

        /// <summary>Call it once for every menu and submenu that has such options.</summary>
        public static void Attach(ToolStripDropDown menu)
        {
            // This event comes before the item's own Click.
            ToolStripItem clicked = null;
            menu.ItemClicked += (s, e) => clicked = e.ClickedItem;
            menu.Closing += (s, e) =>
            {
                if (e.CloseReason == ToolStripDropDownCloseReason.ItemClicked && clicked is Option) e.Cancel = true;
                clicked = null;
            };
        }

        static void KeepOpen(ToolStripItem item)
        {
            var menu = item.Owner as ToolStripDropDown;
            while (menu != null && menu.OwnerItem != null && menu.OwnerItem.Owner is ToolStripDropDown)
                menu = (ToolStripDropDown)menu.OwnerItem.Owner;
            open = menu;
            mouse = Cursor.Position;
            lastMove = Environment.TickCount;
            timer.Start();
        }

        static void CloseWhenIdle()
        {
            if (open == null || open.IsDisposed || !open.Visible)
            {
                timer.Stop();
                open = null;
                return;
            }
            if (Cursor.Position != mouse)
            {
                mouse = Cursor.Position;
                lastMove = Environment.TickCount;
            }
            else if (unchecked(Environment.TickCount - lastMove) >= CloseAfterMs) open.Close();
        }
    }
}
