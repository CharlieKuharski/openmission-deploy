using System;
using System.Diagnostics;
using System.Drawing;
using System.Reflection;
using System.Windows.Forms;

internal partial class Launcher
{
    void BuildLayout()
    {
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = new Font("Segoe UI", 10);
        BackColor = SystemColors.Window;
        ForeColor = SystemColors.WindowText;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(900, 520);

        var content = new TableLayoutPanel {
            Dock = DockStyle.Fill, AutoScroll = true, Padding = new Padding(28),
            ColumnCount = 2, RowCount = 6
        };
        content.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        for (int i = 0; i < content.RowCount; i++)
            content.RowStyles.Add(new RowStyle(SizeType.AutoSize));

        var header = new TableLayoutPanel { AutoSize = true, Dock = DockStyle.Top, ColumnCount = 2, RowCount = 2, Margin = new Padding(0, 0, 0, 24) };
        var avatar = new PictureBox { Size = new Size(60, 60), SizeMode = PictureBoxSizeMode.Zoom, Margin = new Padding(0, 0, 12, 0) };
        using (var input = Assembly.GetExecutingAssembly().GetManifestResourceStream("Avatar.png"))
        using (var original = Image.FromStream(input)) avatar.Image = new Bitmap(original);
        var avatarImage = avatar.Image;
        avatar.Disposed += (s, e) => avatarImage.Dispose();
        header.Controls.Add(avatar, 0, 0);
        header.SetRowSpan(avatar, 2);
        header.Controls.Add(new Label { Text = "Windows setup", AutoSize = true, Font = new Font(Font.FontFamily, 18, FontStyle.Bold) }, 1, 0);
        header.Controls.Add(new Label { Text = Text, AutoSize = true }, 1, 1);
        content.Controls.Add(header, 0, 0);
        content.SetColumnSpan(header, 2);

        string[] names = { "Docker Desktop", "Ollama" };
        for (int i = 0; i < names.Length; i++) {
            content.Controls.Add(new Label { Text = names[i], AutoSize = true, Margin = new Padding(0, 6, 32, 10) }, 0, i + 1);
            var row = new TableLayoutPanel { ColumnCount = 1, RowCount = 2, AutoSize = true, Dock = DockStyle.Top, Margin = new Padding(0, 6, 0, 10) };
            row.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            messages[i] = new Label { Text = "Checking…", AutoSize = true, Dock = DockStyle.Top, Margin = Padding.Empty };
            links[i] = new LinkLabel { AutoSize = true, Dock = DockStyle.Top, Visible = false, Margin = Padding.Empty };
            links[i].LinkClicked += (s, e) => {
                try { Process.Start(new ProcessStartInfo((string)((LinkLabel)s).Tag) { UseShellExecute = true }); }
                catch (System.ComponentModel.Win32Exception ex) { MessageBox.Show(this, ex.Message, Text); }
            };
            row.Controls.Add(messages[i], 0, 0);
            row.Controls.Add(links[i], 0, 1);
            content.Controls.Add(row, 1, i + 1);
        }
        status.Font = new Font(Font, FontStyle.Bold);
        status.Margin = new Padding(0, 22, 0, 8);
        imageProgress.Margin = new Padding(0, 0, 0, 8);
        int progressRow = 3;
        foreach (Control c in new Control[] { status, imageProgress, studio }) {
            content.Controls.Add(c, 0, progressRow++);
            content.SetColumnSpan(c, 2);
        }

        var footer = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, Dock = DockStyle.Bottom, AutoSize = true, Padding = new Padding(12), BackColor = SystemColors.Control };
        footer.Controls.AddRange(new Control[] { start, refresh, stop });
        Controls.Add(content);
        Controls.Add(footer);
        Load += (s, e) => {
            var area = Screen.FromControl(this).WorkingArea;
            MinimumSize = new Size(Math.Min(480, area.Width), Math.Min(300, area.Height));
            Size = new Size(Math.Min(Width, area.Width), Math.Min(Height, area.Height));
            CenterToScreen();
        };
    }
}
