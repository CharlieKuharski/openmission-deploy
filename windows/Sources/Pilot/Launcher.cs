using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Management;
using System.Net;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using System.Xml.Linq;

internal partial class Launcher : Form
{
    readonly Label status = new Label { Dock = DockStyle.Fill, AutoSize = true };
    readonly ProgressBar imageProgress = new ProgressBar { Dock = DockStyle.Top, Height = 16, Visible = false };
    readonly LinkLabel studio = new LinkLabel { AutoSize = true, Visible = false };
    readonly Button start = new Button { Text = "Start OpenMission", AutoSize = true, Enabled = false, Visible = false };
    readonly Button stop = new Button { Text = "Stop", AutoSize = true, Enabled = false };
    readonly Button refresh = new Button { Text = "Check again", AutoSize = true, Visible = false };
    readonly Label[] messages = new Label[2];
    readonly LinkLabel[] links = new LinkLabel[2];
    bool ready, canStop, busy;
    bool? useUbuntu;
    readonly JavaScriptSerializer json = new JavaScriptSerializer();
    readonly string bundle = Path.Combine(Path.GetTempPath(), "OpenMission-" + Guid.NewGuid().ToString("N"));
    const string FailedReady = "Studio did not report a healthy local URL.";
    static string ReleaseTitle()
    {
        const string key = "OPENMISSION_VERSION=";
        using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("release.env"))
        using (var reader = new StreamReader(stream)) {
            string line;
            while ((line = reader.ReadLine()) != null) {
                if (line.StartsWith(key, StringComparison.Ordinal))
                    return "OpenMission " + line.Substring(key.Length).Trim();
            }
        }
        return "OpenMission";
    }

    Launcher()
    {
        Text = ReleaseTitle();
        Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(640, 340);
        MinimumSize = new Size(600, 370);
        var viewport = new TableLayoutPanel {
            Dock = DockStyle.Fill, AutoScroll = true, Padding = new Padding(20),
            ColumnCount = 1, RowCount = 3
        };
        viewport.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        viewport.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        viewport.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        viewport.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        var layout = new TableLayoutPanel {
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Anchor = AnchorStyles.Left | AnchorStyles.Right,
            Margin = Padding.Empty, ColumnCount = 2, RowCount = 7
        };
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        var title = new Label { Text = "Windows setup", AutoSize = true, Font = new Font(Font, FontStyle.Bold) };
        layout.Controls.Add(title, 0, 0);
        layout.SetColumnSpan(title, 2);
        string[] names = {"Docker Desktop", "Ollama"};
        for (int i = 0; i < names.Length; i++) {
            layout.Controls.Add(new Label { Text = names[i], AutoSize = true, Margin = new Padding(3, 8, 15, 0) }, 0, i + 1);
            var row = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true };
            messages[i] = new Label { AutoSize = true, MaximumSize = new Size(420, 0), Text = "Checking…" };
            links[i] = new LinkLabel { AutoSize = true, Visible = false };
            links[i].LinkClicked += (sender, e) => {
                try { Process.Start(new ProcessStartInfo((string)((LinkLabel)sender).Tag) { UseShellExecute = true }); }
                catch (System.ComponentModel.Win32Exception ex) { MessageBox.Show(this, ex.Message, Text); }
            };
            row.Controls.Add(messages[i]);
            row.Controls.Add(links[i]);
            layout.Controls.Add(row, 1, i + 1);
        }
        layout.Controls.Add(status, 0, 3);
        layout.SetColumnSpan(status, 2);
        layout.Controls.Add(imageProgress, 0, 4);
        layout.SetColumnSpan(imageProgress, 2);
        layout.Controls.Add(studio, 0, 5);
        layout.SetColumnSpan(studio, 2);
        studio.LinkClicked += (s,e) => OpenStudio();
        var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill };
        buttons.Controls.AddRange(new Control[] {start, refresh, stop});
        layout.Controls.Add(buttons, 0, 6);
        layout.SetColumnSpan(buttons, 2);
        viewport.Controls.Add(layout, 0, 1);
        Controls.Add(viewport);
        Shown += async (s,e) => await CheckAgain();
        refresh.Click += async (s,e) => await CheckAgain();
        start.Click += async (s,e) => await CheckAgain();
        stop.Click += async (s,e) => {
            if (MessageBox.Show(this, "Stop OpenMission? Active work may be interrupted.", Text, MessageBoxButtons.YesNo) == DialogResult.Yes) await Run(false);
        };
        FormClosing += (s,e) => { if (busy) e.Cancel = true; };
        FormClosed += (s,e) => { if (Directory.Exists(bundle)) Directory.Delete(bundle, true); };
    }
    void SetBusy(bool value)
    {
        busy = value;
        refresh.Enabled = !busy;
        start.Enabled = !busy && ready;
        stop.Enabled = !busy && canStop;
    }
    async Task CheckAgain()
    {
        SetBusy(true);
        ready = canStop = false;
        start.Visible = false;
        status.Text = "Checking this PC…";
        try {
            var checks = await Task.WhenAll(CheckDocker(), CheckOllama());
            for (int i = 0; i < checks.Length; i++) {
                var check = checks[i];
                messages[i].Text = check.Message;
                messages[i].ForeColor = check.Ready ? Color.DarkGreen : SystemColors.ControlText;
                links[i].Text = check.LinkText;
                links[i].Tag = check.Url;
                links[i].Visible = check.Url != null;
            }
            ready = checks.All(check => check.Ready);
            canStop = checks[0].Ready;
            refresh.Visible = !ready;
            if (ready) {
                await Run(true);
            } else {
                status.Text = "Complete the steps above, then choose Check again.";
            }
        } catch (Exception e) {
            refresh.Visible = true;
            status.Text = "Could not finish checking this PC. " + e.Message;
        } finally { SetBusy(false); }
    }
    void Extract()
    {
        var assembly = Assembly.GetExecutingAssembly();
        foreach (var name in assembly.GetManifestResourceNames())
        {
            var path = Path.Combine(bundle, name.Replace('/', Path.DirectorySeparatorChar));
            Directory.CreateDirectory(Path.GetDirectoryName(path));
            using (var input = assembly.GetManifestResourceStream(name))
            using (var output = File.Create(path)) input.CopyTo(output);
        }
    }
    internal static async Task<string> Tool(string exe, string args, int timeout, string directory = null, IDictionary<string,string> environment = null, string input = null, Action<string> onLine = null)
    {
        using (var p = new Process { StartInfo = new ProcessStartInfo(exe, args) {
            UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true } })
        {
            if (directory != null) p.StartInfo.WorkingDirectory = directory;
            if (environment != null) foreach (var pair in environment) p.StartInfo.EnvironmentVariables[pair.Key] = pair.Value;
            p.StartInfo.RedirectStandardInput = input != null;
            p.StartInfo.EnvironmentVariables["WSL_UTF8"] = "1";
            p.Start();
            var stdout = onLine == null ? p.StandardOutput.ReadToEndAsync() : ReadLines(p.StandardOutput, onLine);
            var stderr = p.StandardError.ReadToEndAsync();
            if (input != null) { p.StandardInput.Write(input.Replace("\r\n", "\n")); p.StandardInput.Close(); }
            if (!await Task.Run(() => p.WaitForExit(timeout))) {
                try { p.Kill(); } catch (InvalidOperationException) { }
                throw new TimeoutException(Path.GetFileName(exe) + " timed out.");
            }
            var output = await stdout; var error = await stderr;
            if (p.ExitCode != 0) {
                var detail = (error + "\n" + output).Replace("\0","").Trim();
                throw new InvalidOperationException(detail.Length > 0 ? detail : Path.GetFileName(exe) + " exited with code " + p.ExitCode + ".");
            }
            return output.Replace("\0","");
        }
    }
    static async Task<string> ReadLines(StreamReader reader, Action<string> onLine)
    {
        var output = new StringBuilder();
        string line;
        while ((line = await reader.ReadLineAsync()) != null) {
            onLine(line);
            output.AppendLine(line);
        }
        return output.ToString();
    }

    void ShowImageProgress(int count, int total, string image)
    {
        imageProgress.Maximum = total;
        imageProgress.Value = count;
        imageProgress.Visible = true;
        status.Text = count == total ? total + " of " + total + " images ready. Starting Studio…"
            : count + " of " + total + " images ready · " + image.Split('@')[0];
    }

    void ReadUbuntuProgress(string line)
    {
        var match = Regex.Match(line, @"^OM_IMAGES (\d+) (\d+) (\S+)$");
        int readyImages, total;
        if (match.Success && int.TryParse(match.Groups[1].Value, out readyImages)
            && int.TryParse(match.Groups[2].Value, out total) && total > 0 && readyImages <= total)
            ShowImageProgress(readyImages, total, match.Groups[3].Value);
    }

    void OpenStudio()
    {
        try { Process.Start(new ProcessStartInfo(studio.Text) { UseShellExecute = true }); }
        catch (System.ComponentModel.Win32Exception) { status.Text = "Open this address in your browser."; }
    }

    static async Task<string> Wsl(string args, int timeout, Action<string> onLine)
    {
        string wsl = Path.Combine(Environment.SystemDirectory, "wsl.exe");
        if (!File.Exists(wsl)) throw new Exception("Install WSL 2 and Ubuntu, then retry.");
        return await Tool(wsl, args, timeout, onLine: onLine);
    }
    static async Task<bool> HasPreviousApi(string docker, string directory)
    {
        if (File.Exists(Path.Combine(directory, ".env"))) return false;
        string previous = await Tool(docker,
            "ps -aq --filter label=com.docker.compose.project=openmission-windows --filter label=com.docker.compose.service=api --filter label=com.docker.compose.oneoff=False", 15000);
        return !String.IsNullOrWhiteSpace(previous);
    }
    async Task Run(bool launch)
    {
        SetBusy(true);
        try {
            if (launch) studio.Visible = false;
            Extract();
            string action = launch ? "start" : "stop";
            status.Text = launch ? "Starting OpenMission. Docker will pull any missing images…" : "Stopping OpenMission…";
            string report = launch ? await Task.Run(() => Hardware()) : "";
            string url;
            var directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OpenMission", "Runtime");
            if (useUbuntu == null) {
                // Volumes and one-off prepare containers can be left by failed installers.
                // Only a regular API container identifies a previous installation.
                if (!await HasPreviousApi(dockerCommand, directory)) {
                    useUbuntu = false;
                } else {
                    var choice = MessageBox.Show(this,
                        "Start the Windows installation with its own project storage? Your previous Ubuntu workspace stays on disk." +
                        Environment.NewLine + Environment.NewLine +
                        "Yes: use Windows.  No: use the previous Ubuntu installation.  Cancel: take no action.",
                        Text, MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question, MessageBoxDefaultButton.Button1);
                    if (choice == DialogResult.Cancel) {
                        status.Text = "Setup canceled."; start.Visible = ready; return;
                    }
                    useUbuntu = choice == DialogResult.No;
                }
            }
            if (useUbuntu.Value) {
                status.Text = "Using the previous Ubuntu installation…";
                string output = await Wsl("--distribution Ubuntu --cd \"" + bundle + "\" --exec env OPENMISSION_SHOW_IMAGE_PROGRESS=1 bash ./start-wsl.sh " + action + " " + report, 1200000, ReadUbuntuProgress);
                var match = Regex.Match(output, @"(?m)^OpenMission \S+ is ready at (http://127\.0\.0\.1:[0-9]+)\s*$");
                if (launch && !match.Success) throw new Exception(FailedReady);
                url = match.Groups[1].Value;
            } else {
                status.Text = launch ? "Starting from Windows using Docker-managed storage…" : "Stopping the Windows installation…";
                url = await new WindowsRuntime(dockerCommand, directory, "openmission-windows-native").Run(bundle, launch, report, ShowImageProgress);
            }
            if (launch) {
                var health = await Request(url + "/api/health");
                if ((string)health["status"] != "ok") throw new InvalidOperationException(FailedReady);
                studio.Text = url;
                studio.Visible = true;
                status.Text = "OpenMission Studio is ready.";
                OpenStudio();
            } else {
                studio.Visible = false;
                status.Text = "OpenMission stopped.";
            }
            start.Visible = !launch;
        } catch (Exception e) {
            start.Visible = ready;
            status.Text = "Setup needs attention. Correct the issue, then retry.";
            var path = useUbuntu == true ? "Previous Ubuntu installation" : useUbuntu == false ? "Windows installation" : "Installation detection";
            MessageBox.Show(this, path + Environment.NewLine + e.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        } finally { imageProgress.Visible = false; SetBusy(false); }
    }
    static long Memory()
    {
        using (var query = new ManagementObjectSearcher("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem"))
        using (var rows = query.Get()) foreach (ManagementObject row in rows) return Convert.ToInt64(row["TotalPhysicalMemory"]);
        return 0;
    }
    string Hardware()
    {
        long ram = 0, gpu = 0;
        // A hardware profile is optional. Setup can still start using manual model selection.
        try { ram = Memory(); }
        catch (Exception e) when (e is ManagementException || e is UnauthorizedAccessException ||
                                  e is System.Runtime.InteropServices.COMException || e is NotImplementedException) { return ""; }
        if (ram <= 0) return "";
        string path = Path.Combine(bundle, "display.xml");
        try {
            Tool(Path.Combine(Environment.SystemDirectory,"dxdiag.exe"), "/whql:off /x \"" + path + "\"", 30000).GetAwaiter().GetResult();
            var cards = XDocument.Load(path).Descendants().Where(x => x.Name.LocalName == "DisplayDevice" || x.Name.LocalName == "RenderDevice");
            var sizes = new Dictionary<string,long>();
            foreach (var c in cards) {
                string name = (string)c.Element("CardName") ?? "";
                if (name.StartsWith("Microsoft Basic") || (string)c.Element("HybridGraphicsGPU") == "Integrated") continue;
                var m = Regex.Match((string)c.Element("DedicatedMemory") ?? "", @"^\s*(\d+)\s*MB\s*$");
                if (m.Success && m.Groups[1].Value != "0") sizes[(string)c.Element("DeviceKey") ?? name] = long.Parse(m.Groups[1].Value)*1048576;
            }
            if (sizes.Count == 1) gpu = sizes.Values.First();
        } catch (Exception) { /* GPU probing is optional. Studio supports manual model selection. */ }
        var now = DateTime.UtcNow.ToString("o");
        var group = new {status="unavailable",source="windows-installer",collectedAt=now};
        var data = new {version=1,collectedAt=now,host=new {status="ready",source="windows-installer",collectedAt=now,os="windows",architecture="amd64",memoryBytes=ram,gpuMemoryBytes=gpu},docker=group,ollama=group};
        return Convert.ToBase64String(Encoding.UTF8.GetBytes(json.Serialize(data)));
    }
    async Task<dynamic> Request(string url, int timeout=30000)
    {
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.Proxy=null; req.AllowAutoRedirect=false; req.Timeout=timeout; req.ReadWriteTimeout=timeout;
        return await Task.Run(() => {
            using (var response=req.GetResponse())
            using (var r=new StreamReader(response.GetResponseStream())) return json.DeserializeObject(r.ReadToEnd());
        });
    }
    [STAThread] static void Main() { Application.EnableVisualStyles(); Application.Run(new Launcher()); }
}
