using System;
using System.ComponentModel;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

internal partial class Launcher
{
    internal const string DockerDownload = "https://docs.docker.com/desktop/setup/install/windows-install/";
    internal const string OllamaDownload = "https://ollama.com/download/windows";

    internal class Check
    {
        internal readonly string Message, LinkText, Url;
        internal readonly bool Ready;
        internal Check(string message, bool ready = false, string linkText = null, string url = null)
        {
            Message = message;
            Ready = ready;
            LinkText = linkText;
            Url = url;
        }
    }

    static string InstalledFile(string relative, string command)
    {
        foreach (var root in new[] { Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                                     Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) }) {
            var candidate = Path.Combine(root, relative);
            if (File.Exists(candidate)) return candidate;
        }
        foreach (var folder in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(new[] { Path.PathSeparator }, StringSplitOptions.RemoveEmptyEntries)) {
            if (String.IsNullOrWhiteSpace(folder)) continue;
            var candidate = Path.Combine(folder.Trim().Trim(new[] { '"' }), command);
            if (File.Exists(candidate)) return candidate;
        }
        return null;
    }

    static async Task<string> Probe(string exe, string arguments, int timeout = 10000)
    {
        if (exe == null) return null;
        try { return (await Tool(exe, arguments, timeout)).Trim(); }
        catch (Exception e) when (e is InvalidOperationException || e is Win32Exception || e is TimeoutException) { return null; }
    }

    string dockerCommand;

    async Task<Check> CheckDocker()
    {
        dockerCommand = InstalledFile(@"Docker\Docker\resources\bin\docker.exe", "docker.exe")
                     ?? InstalledFile(@"Programs\DockerDesktop\resources\bin\docker.exe", "docker.exe");
        if (dockerCommand == null)
            return new Check("Docker Desktop was not found on this PC.", false, "Download Docker Desktop", DockerDownload);
        var engine = await Probe(dockerCommand, "info --format {{.OSType}}");
        if (engine == null) return new Check("Open Docker Desktop and wait for its engine to start.");
        if (engine != "linux") return new Check("In Docker Desktop, switch to Linux containers.");
        return await CheckUbuntu();
    }

    static string WslExe { get { return Path.Combine(Environment.SystemDirectory, "wsl.exe"); } }
    const string UbuntuExec = "--distribution Ubuntu --exec ";

    async Task<Check> CheckUbuntu()
    {
        string distros = await Probe(WslExe, "--list --verbose", 60000) ?? "";
        Match ubuntu = Regex.Match(distros, @"^[ \t*]*Ubuntu[ \t]+[^\r\n]*?[ \t]+([12])[ \t]*\r?$",
            RegexOptions.Multiline | RegexOptions.IgnoreCase);
        if (!ubuntu.Success)
            return new Check("Install Ubuntu using wsl --install -d Ubuntu in administrator PowerShell. Open Ubuntu once to finish setup, then choose Check again.");
        if (ubuntu.Groups[1].Value != "2")
            return new Check("In PowerShell run wsl --set-version Ubuntu 2, then choose Check again.");
        string engine = await Probe(WslExe, UbuntuExec + "docker info --format {{.ID}}", 60000);
        if (String.IsNullOrWhiteSpace(engine) || engine != await Probe(dockerCommand, "info --format {{.ID}}"))
            return new Check("In Docker Desktop, open Settings → Resources → WSL Integration. Enable Ubuntu, apply the change, then choose Check again.");
        if (await Probe(WslExe, UbuntuExec + "docker compose version --short", 60000) == null)
            return new Check("Docker Compose is unavailable in Ubuntu. Check Docker Desktop’s WSL integration for Ubuntu, then choose Check again.");
        return new Check("Ready · Ubuntu (WSL 2)", true);
    }

    internal static Check OllamaState(bool responding, bool installed)
    {
        if (responding) return new Check("Ready", true);
        if (installed) return new Check("Open Ollama from the Windows Start menu, then check again.");
        return new Check("Ollama was not found on this PC.", false, "Download Ollama", OllamaDownload);
    }

    async Task<Check> CheckOllama()
    {
        try {
            var response = await Request("http://127.0.0.1:11434/api/tags", timeout: 5000);
            if (response != null && response.ContainsKey("models")) return OllamaState(true, true);
        } catch (Exception e) when (e is System.Net.WebException || e is ArgumentException || e is InvalidOperationException || e is Microsoft.CSharp.RuntimeBinder.RuntimeBinderException) { }
        return OllamaState(false, InstalledFile(@"Programs\Ollama\ollama.exe", "ollama.exe") != null);
    }
}
