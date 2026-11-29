// Making a game try its own online connection, so the installer can watch the answer.
//
// Patching is only half the job: whether Photon accepts the result depends on the app
// id, the auth type, the region and the account, and nothing on disk records what
// Photon said last time. Clicking the game's menus to find out needs to know where
// every game keeps its Play button.
//
// So the game is asked to connect instead. This runs inside the game's own managed
// runtime, after Unity is up, and calls Photon's own client — the same one the player
// would reach through the menus. Whatever Photon answers is written to
// `macsteam-autopilot.log`, where the installer reads it.
//
// Loaded by MacsteamAutopilot.dll (the native shim), which is loaded from the fix's
// dlllist. Only acts when `macsteam-autopilot.on` is beside the game, so a normal
// launch is untouched.
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Threading;

namespace Macsteam {
    public static class Autopilot {

        static string _folder;
        static string _log;

        /// Entry point, called by the shim on a worker thread. The folder is passed in:
        /// the assembly is loaded from memory, so it has no location of its own.
        public static void Run(string folder) {
            try {
                _folder = folder;
                _log = Path.Combine(_folder, "macsteam-autopilot.log");
                string flag = Path.Combine(_folder, "macsteam-autopilot.on");
                string master = Path.Combine(_folder, "macsteam-photon-master.txt");
                bool asked = File.Exists(flag);
                bool reroute = File.Exists(master);
                // Nothing to do at all on a game that is on Photon's own network and was
                // not asked to prove anything, so a normal launch costs one file check.
                if (!asked && !reroute) return;
                Say("start base=" + _folder);

                Type photon = WaitForPhoton(120);
                if (photon == null) { Say("fail no-photon"); return; }
                Say("photon " + photon.Assembly.GetName().Name);

                if (!asked) {
                    // Not a test: the game needs its settings pointed at their master
                    // before the player connects, and nothing else.
                    if (reroute) { WaitForEngine(); ApplyMaster(photon, master); }
                    return;
                }

                // The game has to be past its splash screens before Photon will hold a
                // connection, and there is no signal for "the menu is up". Its own clock
                // is the closest thing: the engine has started and been up for a while,
                // which a connect during loading would not be.
                WaitForEngine();
                // Touching the settings a second into startup hangs: Unity is still
                // loading assemblies and the class being read is not settled yet. The
                // engine's own clock is the signal that it is safe.
                if (reroute) ApplyMaster(photon, master);
                if (IsOn(photon)) { Say("ok already-connected"); return; }

                Say("settings " + Text(photon, "AppSettings", "PhotonServerSettings", null));
                Set(photon, "NickName", "macSteam");
                Say("connecting");

                // A refusal within the first seconds of an engine can be the game still
                // settling rather than a wrong patch, so it is asked once more.
                string outcome = "";
                for (int attempt = 0; attempt < 2; attempt++) {
                    Invoke(photon, "ConnectUsingSettings", new object[0]);
                    outcome = Follow(photon, 45);
                    Say(outcome);
                    if (outcome.StartsWith("ok")) break;
                    if (outcome.Contains("timeout")) break;
                    if (!EarlyInEngine()) break;
                    Thread.Sleep(TimeSpan.FromSeconds(12));
                    if (IsOn(photon)) { outcome = "ok already-connected"; break; }
                }
                if (!outcome.StartsWith("ok")) return;

                // Leave it as found: a connection held open would block the player's own.
                Thread.Sleep(TimeSpan.FromSeconds(1));
                Invoke(photon, "Disconnect", new object[0]);
                Say("done");
            } catch (Exception e) {
                Say("fail exception " + e.GetType().Name + ": " + e.Message);
            }
        }

        /// Points the client at OnlineFix's master server.
        ///
        /// Their plugin patches `get_NameServerAddress` to return this host and port;
        /// setting the same two fields on the settings the client is handed comes to the
        /// same thing, and does not depend on the shape of the assembly.
        static void ApplyMaster(Type photon, string file) {
            try {
                Say("master entered");
                string text = File.ReadAllText(file).Trim();
                Say("master text=" + text);
                int colon = text.IndexOf(':');
                if (colon <= 0) return;
                string host = text.Substring(0, colon);
                string rest = text.Substring(colon + 1);
                string region = "";
                int newline = rest.IndexOf('\n');
                if (newline >= 0) {
                    region = rest.Substring(newline + 1).Trim();
                    rest = rest.Substring(0, newline).Trim();
                }
                int port;
                if (!int.TryParse(rest, out port)) return;

                // The settings field is read directly, not through the property: that
                // getter falls back to `Resources.Load`, a Unity call, and on a worker
                // thread it blocks for ever. The game fills the field itself when it
                // starts, so it is waited for rather than loaded here.
                Say("master asking for settings");
                object settings = ServerSettings(photon);
                Say("master settings " + (settings == null ? "null" : "found"));
                for (int i = 0; i < 80 && settings == null; i++) {
                    Thread.Sleep(250);
                    settings = ServerSettings(photon);
                }
                if (settings == null) { Say("fail no-server-settings"); return; }
                object app = Get(settings.GetType(), "AppSettings", settings);
                Say("master app " + (app == null ? "null" : "found"));
                if (app == null) return;

                // Their master wants the region named in the Authenticate request
                // ("Missing value 210"), so the client is kept on the name-server flow
                // with a fixed region: that is the path that sends one.
                SetOn(app, "UseNameServer", true);
                SetOn(app, "Server", host);
                SetOn(app, "Port", port);
                // Their server listens on UDP 5058 only, and the port a client derives
                // from the protocol is what decides whether it is asked there at all.
                SetEnum(app, "Protocol", "Udp");
                // The region their master serves. A client that asks for none is refused
                // with `InvalidRegion`, so it is asked for by name.
                SetOn(app, "FixedRegion", region);
                Say("master region " + region);
                Say("master " + host + ":" + port + (region.Length > 0 ? " region=" + region : ""));
            } catch (Exception e) {
                Say("fail master " + e.GetType().Name);
            }
        }

        /// How long the engine has to have been running before Photon is touched, in
        /// seconds since the application started. R.E.P.O. and its kind spend a minute
        /// on shaders with a cold cache, and a connect during that is refused.
        static readonly TimeSpan Settle = TimeSpan.FromSeconds(25);
        static readonly TimeSpan SettleWarm = TimeSpan.FromSeconds(8);

        /// Waits on the game's own clock rather than on a guess: a fixed sleep either
        /// wastes time on a warm start or connects too early on a cold one.
        static void WaitForEngine() {
            bool warm = File.Exists(Path.Combine(_folder, "macsteam-autopilot.warm"));
            try { File.WriteAllText(Path.Combine(_folder, "macsteam-autopilot.warm"), "1"); } catch {}
            TimeSpan wanted = warm ? SettleWarm : Settle;
            DateTime deadline = DateTime.UtcNow.AddSeconds(90);
            while (DateTime.UtcNow < deadline) {
                double up = EngineSeconds();
                if (up < 0 || TimeSpan.FromSeconds(up) >= wanted) return;
                Thread.Sleep(500);
            }
        }

        /// The settings object, read through its private backing field so no Unity load
        /// is triggered, or nil while the game has not made one yet.
        static object ServerSettings(Type photon) {
            try {
                FieldInfo field = photon.GetField("photonServerSettings",
                    BindingFlags.NonPublic | BindingFlags.Public | BindingFlags.Static);
                return field == null ? null : field.GetValue(null);
            } catch { return null; }
        }

        /// `Time.realtimeSinceStartup`, or -1 when this build does not expose it.
        static double EngineSeconds() {
            try {
                Type time = null;
                foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                    if (assembly.GetName().Name != "UnityEngine.CoreModule") continue;
                    time = assembly.GetType("UnityEngine.Time", false);
                    if (time != null) break;
                }
                object value = time == null ? null : Get(time, "realtimeSinceStartup", null);
                return value is float ? (float)value : -1;
            } catch { return -1; }
        }

        static Type WaitForPhoton(int halfSeconds) {
            for (int i = 0; i < halfSeconds; i++) {
                Type found = Find();
                if (found != null) return found;
                Thread.Sleep(500);
            }
            // A game that has not gone online yet has never touched Photon, so its
            // classes are still unloaded. Loading the shipped Photon assemblies is
            // enough to reach them, and is what the game would do itself.
            LoadPhoton();
            for (int i = 0; i < 20; i++) {
                Type found = Find();
                if (found != null) return found;
                Thread.Sleep(250);
            }
            return null;
        }

        static void LoadPhoton() {
            foreach (string managed in ManagedFolders()) {
                string[] names;
                try { names = Directory.GetFiles(managed, "*.dll"); } catch { continue; }
                foreach (string name in names) {
                    string file = Path.GetFileNameWithoutExtension(name).ToLowerInvariant();
                    if (!file.StartsWith("photon")) continue;
                    try { Assembly.LoadFrom(name); } catch { }
                }
            }
        }

        /// The game's `_Data/Managed` folders, where its own Photon assemblies sit.
        static List<string> ManagedFolders() {
            var found = new List<string>();
            try {
                foreach (string data in Directory.GetDirectories(_folder, "*_Data")) {
                    string managed = Path.Combine(data, "Managed");
                    if (Directory.Exists(managed)) found.Add(managed);
                }
            } catch { }
            return found;
        }

        /// Photon's client, whatever the game calls it: PUN2 puts it in
        /// `Photon.Pun.PhotonNetwork`, an older PUN in the global `PhotonNetwork`, and a
        /// game that bundles Photon into its own code keeps it there. Only the type name
        /// is depended on, so every version matches and none has to be listed.
        static readonly string[] Names = {
            "Photon.Pun.PhotonNetwork", "Photon.Realtime.PhotonNetwork", "PhotonNetwork",
        };

        static Type Find() {
            Assembly[] loaded = AppDomain.CurrentDomain.GetAssemblies();
            foreach (string name in Names) {
                foreach (Assembly assembly in loaded) {
                    Type type = Quiet(assembly, name);
                    if (type != null) return type;
                }
            }
            // A renamed namespace, or a build that nests it somewhere unexpected: any
            // type called PhotonNetwork whose class offers the client will do.
            foreach (Assembly assembly in loaded) {
                Type[] types;
                try { types = assembly.GetTypes(); } catch { continue; }
                foreach (Type type in types) {
                    if (type.Name == "PhotonNetwork" && type.GetProperty("IsConnected") != null) {
                        return type;
                    }
                }
            }
            return null;
        }

        static Type Quiet(Assembly assembly, string name) {
            try { return assembly.GetType(name, false); } catch { return null; }
        }

        static bool IsOn(Type photon) {
            object value = Get(photon, "IsConnected", null);
            return value is bool && (bool)value;
        }

        /// Watches the client state until it either authenticates or gives up, and
        /// turns the end of it into the one line the installer needs. Photon's states
        /// are read by name, so a version without one of them simply never matches.
        static string Follow(Type photon, int seconds) {
            DateTime deadline = DateTime.UtcNow.AddSeconds(seconds);
            string seen = "";
            while (DateTime.UtcNow < deadline) {
                string state = Text(photon, "NetworkClientState", null, null);
                if (state != seen) {
                    seen = state;
                    Say("state " + state);
                    // What their master says it serves, while it is still connected.
                    Say("regions " + RegionList(photon));
                    if (state.Contains("ConnectedToMaster") || state.Contains("Joined")
                        || state.Contains("ConnectedToGameserver") || state == "Connected") {
                        return "ok " + state;
                    }
                }
                if (state.Contains("Disconnected") || state.Contains("Error")) {
                    string cause = Text(photon, "DisconnectedCause", "NetworkingClient", null);
                    string detail = Text(photon, "DisconnectedCauseMessage", "NetworkingClient", null);
                    string message = Text(photon, "DisconnectMessage", "NetworkingClient", null);
                    string server = Text(photon, "CloudRegion", "NetworkingClient", null);
                    return "fail " + cause
                        + (detail.Length > 0 ? " " + detail : "")
                        + (server.Length > 0 ? " region=" + server : "")
                        + (message.Length > 0 ? " said=" + message : "");
                }
                Thread.Sleep(400);
            }
            return "fail timeout at " + seen;
        }

        /// The regions the client has been offered, by name.
        static string RegionList(Type photon) {
            try {
                object client = Get(photon, "NetworkingClient", null);
                if (client == null) return "-";
                object handler = Get(client.GetType(), "RegionHandler", client);
                if (handler == null) return "-";
                object list = Get(handler.GetType(), "EnabledRegions", handler);
                var regions = list as System.Collections.IEnumerable;
                if (regions == null) return "-";
                var names = new List<string> { };
                foreach (object region in regions) {
                    if (region == null) continue;
                    object code = Get(region.GetType(), "Code", region);
                    names.Add(code == null ? "?" : code.ToString());
                }
                return names.Count == 0 ? "-" : string.Join(",", names.ToArray());
            } catch { return "-"; }
        }

        // MARK: - reflection

        static object Get(Type type, string name, object instance) {
            try {
                PropertyInfo property = type.GetProperty(name,
                    BindingFlags.Public | BindingFlags.Static | BindingFlags.Instance);
                if (property != null) {
                    return property.GetValue(instance, null);
                }
                FieldInfo field = type.GetField(name,
                    BindingFlags.Public | BindingFlags.Static | BindingFlags.Instance);
                if (field != null) return field.GetValue(instance);
            } catch {}
            return null;
        }

        /// A static property, or a property of a static property of the type — the
        /// shape `NetworkingClient.DisconnectedCause` has. `outer` names the holder.
        static string Text(Type type, string name, string outer, string unused2) {
            try {
                object holder = outer == null ? null : Get(type, outer, null);
                Object value = holder == null ? Get(type, name, null) : Get(holder.GetType(), name, holder);
                if (value == null) return "";
                string text = value.ToString();
                // An enum prints its name; an object prints its type.
                return text;
            } catch { return ""; }
        }

        /// Sets an instance member to a named value of its own enum type.
        static void SetEnum(object target, string name, string value) {
            try {
                FieldInfo field = target.GetType().GetField(name,
                    BindingFlags.Public | BindingFlags.Instance);
                object current = field == null ? null : field.GetValue(target);
                if (current == null) return;
                field.SetValue(target, Enum.Parse(current.GetType(), value, true));
            } catch {}
        }

        /// Sets an instance member.
        static void SetOn(object target, string name, object value) {
            try {
                Type type = target.GetType();
                PropertyInfo property = type.GetProperty(name,
                    BindingFlags.Public | BindingFlags.Instance);
                if (property != null && property.CanWrite) {
                    property.SetValue(target, value, null);
                    return;
                }
                FieldInfo field = type.GetField(name, BindingFlags.Public | BindingFlags.Instance);
                if (field != null) field.SetValue(target, value);
            } catch {}
        }

        static void Set(Type type, string name, object value) {
            try {
                PropertyInfo property = type.GetProperty(name, BindingFlags.Public | BindingFlags.Static);
                if (property != null && property.CanWrite) { property.SetValue(null, value, null); return; }
                FieldInfo field = type.GetField(name, BindingFlags.Public | BindingFlags.Static);
                if (field != null) field.SetValue(null, value);
            } catch {}
        }

        static void Invoke(Type type, string name, object[] args) {
            MethodInfo method = type.GetMethod(name, BindingFlags.Public | BindingFlags.Static,
                null, new Type[0], null);
            if (method == null) throw new MissingMethodException(name);
            method.Invoke(null, args);
        }

        static bool EarlyInEngine() {
            double up = EngineSeconds();
            return up >= 0 && up < 45;
        }

        static void Say(string line) {
            try {
                File.AppendAllText(_log, DateTime.UtcNow.ToString("HH:mm:ss") + " " + line + "\n");
            } catch {}
        }
    }
}
