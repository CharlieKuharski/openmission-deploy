using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

// Windows owns the launch configuration. Docker owns the workspace and database.
internal sealed class WindowsRuntime
{
    readonly string docker, directory, project;
    readonly Dictionary<string,string> environment = new Dictionary<string,string>();
    const string compose = "compose --env-file .env -f compose.yaml -f compose.native.yaml ";

    internal WindowsRuntime(string docker, string directory, string project)
    {
        this.docker = docker;
        this.directory = directory;
        this.project = project;
        environment["COMPOSE_PROJECT_NAME"] = project;
    }

    string operation = "Inspecting the installation";

    async Task<string> Docker(string args, string input = null)
    {
        try { return await Launcher.Tool(docker, args, 1200000, directory, environment, input); }
        catch (Exception error) when (error is InvalidOperationException || error is TimeoutException || error is System.ComponentModel.Win32Exception) {
            throw new InvalidOperationException(operation + " failed." + Environment.NewLine + error.Message, error);
        }
    }

    static void CreateEnvironment(string source, string destination)
    {
        if (File.Exists(destination)) return;
        string[] keys = {"HERMES_API_KEY", "BROWSERLESS_TOKEN", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"};
        var lines = File.ReadAllLines(source);
        using (var rng = RandomNumberGenerator.Create()) {
            foreach (string key in keys) {
                int i = Array.FindIndex(lines, line => line.StartsWith(key + "=", StringComparison.Ordinal));
                if (i < 0) throw new InvalidDataException("Missing release setting " + key);
                var bytes = new byte[32];
                rng.GetBytes(bytes);
                lines[i] = key + "=" + BitConverter.ToString(bytes).Replace("-", "");
            }
        }
        string temp = destination + "." + Guid.NewGuid().ToString("N");
        try { File.WriteAllLines(temp, lines); File.Move(temp, destination); }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }

    internal static async Task PrepareImages(string[] images, Func<string,Task<string>> run, Action<int,int,string> progress)
    {
        int ready = 0;
        foreach (string reference in images) {
            if (!Regex.IsMatch(reference, @"^[a-zA-Z0-9][a-zA-Z0-9./:_@-]*$"))
                throw new InvalidDataException("Invalid image in Compose configuration.");
            progress(ready, images.Length, reference);
            try { await run("image inspect --format {{.Id}} " + reference); }
            catch (InvalidOperationException error) when (
                error.Message.IndexOf("no such image", StringComparison.OrdinalIgnoreCase) >= 0 ||
                error.Message.IndexOf("no such object", StringComparison.OrdinalIgnoreCase) >= 0) {
                await run("pull --quiet " + reference);
            }
            ready++;
        }
        if (ready > 0) progress(ready, images.Length, "-");
    }

    internal async Task<string> Run(string bundle, bool start, string hardware, Action<int,int,string> progress)
    {
        Directory.CreateDirectory(directory);
        using (File.Open(Path.Combine(directory, ".launcher.lock"), FileMode.OpenOrCreate, FileAccess.Write, FileShare.None)) {
            var active = (await Docker("ps -q --filter label=com.docker.compose.project=" + project)).Trim();
            if (!start && active.Length == 0) return null;
            if (start) {
                foreach (var name in new[] {"compose.yaml", "compose.native.yaml", "searxng/settings.yml"}) {
                    var target = Path.Combine(directory, name);
                    var source = Path.Combine(bundle, name);
                    if (File.Exists(target) && File.ReadAllBytes(target).SequenceEqual(File.ReadAllBytes(source))) continue;
                    if (active.Length > 0) throw new InvalidOperationException("Stop OpenMission before updating its runtime configuration.");
                    Directory.CreateDirectory(Path.GetDirectoryName(target));
                    File.Copy(source, target, true);
                }
                CreateEnvironment(Path.Combine(bundle, "release.env"), Path.Combine(directory, ".env"));
            }
            operation = "Opening the project volume";
            string volume = project + "_workspace";
            if (start) await Docker("volume create " + volume);
            string mount = (await Docker("volume inspect --format {{.Mountpoint}} " + volume)).Trim();
            if (!mount.StartsWith("/", StringComparison.Ordinal)) throw new InvalidOperationException("Docker returned an invalid workspace location.");
            environment["OM_DAEMON_WORKSPACE"] = mount;
            if (!start) { operation = "Stopping the Windows services"; await Docker(compose + "stop"); return null; }

            string version = File.ReadLines(Path.Combine(bundle, "release.env")).Single(line => line.StartsWith("OPENMISSION_VERSION=", StringComparison.Ordinal));
            environment["OPENMISSION_VERSION"] = version.Substring(version.IndexOf('=') + 1);
            operation = "Reading the Windows Compose configuration";
            dynamic config = new JavaScriptSerializer().DeserializeObject(await Docker(compose + "config --format json"));
            string image = config["services"]["api"]["image"];
            if (!Regex.IsMatch(image, @"^[a-zA-Z0-9][a-zA-Z0-9./:_@-]*$")) throw new InvalidDataException("Invalid API image in Compose configuration.");
            if (active.Length == 0) {
                operation = "Preparing the Compose images";
                var services = (IDictionary<string,object>)config["services"];
                var images = services.Values.Select(service => (string)((IDictionary<string,object>)service)["image"]).Distinct().ToArray();
                await PrepareImages(images, args => Docker(args), progress);
            }
            operation = "Checking the Docker engine socket";
            string gid = (await Docker("run --rm --no-healthcheck --mount type=bind,source=/var/run/docker.sock,target=/var/run/docker.sock --entrypoint stat " + image + " -c %g /var/run/docker.sock")).Trim();
            if (!Regex.IsMatch(gid, @"^\d+$")) throw new InvalidDataException("Could not read the Docker socket group.");
            environment["OPENMISSION_DOCKER_GID"] = gid;

            if (active.Length == 0) {
                operation = "Preparing the database and project volumes";
                await Docker(compose + "run --rm --no-deps --user 0 api /app/openmission-api prepare-runtime");
                operation = "Starting the Windows services";
                await Docker(compose + "up -d --wait --wait-timeout 240");
            } else {
                string id = (await Docker(compose + "ps -a -q api")).Trim();
                if (id.Length > 0 && (await Docker("inspect --format {{.Config.Image}} " + id)).Trim() != image)
                    throw new InvalidOperationException("Stop OpenMission before starting a different runtime version.");
                operation = "Starting the Windows services";
                await Docker(compose + "up -d --no-recreate --wait --wait-timeout 240");
            }

            operation = "Checking the services and Ollama";
            await Docker(compose + "exec -T api wget -q -T 10 -O /dev/null http://host.docker.internal:11434/api/tags");
            await Docker(compose + "exec -T --user hermes hermes-gateway docker version --format {{.Server.Version}}");
            await Docker(compose + "exec -T --user hermes hermes-gateway /opt/hermes/.venv/bin/python -c \"import urllib.request; urllib.request.urlopen('http://host.docker.internal:11434/api/tags', timeout=10).close()\"");
            operation = "Sharing a project with its application container";
            await Docker(compose + "exec -T api sh -s -- " + image + " " + hardware, File.ReadAllText(Path.Combine(bundle, "check-runtime.sh")));
            operation = "Finding the Studio address";
            string address = (await Docker(compose + "port ui 8080")).Trim();
            if (!Regex.IsMatch(address, @"^127\.0\.0\.1:\d+$")) throw new InvalidDataException("Expected a local Studio URL.");
            return "http://" + address;
        }
    }
}
