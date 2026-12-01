using System;
using System.ComponentModel;
using System.IO;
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

    static async Task<string> Probe(string exe, string arguments)
    {
        if (exe == null) return null;
        try { return (await Tool(exe, arguments, 10000)).Trim(); }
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
        if (await Probe(dockerCommand, "compose version --short") == null)
            return new Check("Docker Compose is unavailable. Check your Docker Desktop installation.", false, "Get Docker Desktop", DockerDownload);
        return new Check("Ready", true);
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
