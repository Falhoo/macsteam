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
        /// What the file beside the game asked of the auth: "" for our own custom
        /// values, `game` to leave the game's own alone, or `ticket:<text>`.
        static string _auth = "";
        /// The region the game should put in a lobby it makes, when the file names one.
        static string _lobbyRegion = "";

        /// Entry point, called by the shim on a worker thread. The folder is passed in:
        /// the assembly is loaded from memory, so it has no location of its own.
        public static void Run(string folder) {
            try {
                _folder = folder;
                _log = Path.Combine(_folder, "macsteam-autopilot.log");
                string flag = Path.Combine(_folder, "macsteam-autopilot.on");
                string master = Path.Combine(_folder, "macsteam-photon-master.txt");
                // `File.Exists` answers yes for names that are not there (see Has), so
                // the handshake files are found by reading the folder instead.
                bool asked = Has("on");
                bool reroute = Read(master) != null;
                // Nothing to do at all on a game that is on Photon's own network and was
                // not asked to prove anything, so a normal launch costs one file check.
                if (!asked && !reroute) return;
                Say("start base=" + _folder
                    + " flags=" + Flags());

                Type photon = WaitForPhoton(120);
                if (photon == null) { Say("fail no-photon"); return; }
                Say("photon " + photon.Assembly.GetName().Name);
                // A one-off reading of what the game's own Steam side answers, for
                // working out why a menu will not open a lobby.
                if (Has("probe")) {
                    WaitForEngine();
                    Say("probe steam-valid " + ProbeValid());
                    Say("probe lobby " + ProbeLobby());
                }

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
                // OnlineFix's plugin forces the auth type to Custom on every
                // OpAuthenticate. Photon sends "None" when there are no auth values at
                // all, and their master answers that with "Authentication type 'None'
                // not supported", so the client is given Custom auth values of its own.
                // The game's own auth values are the ones their master accepts: a
                // client with none is answered "Authentication type 'None' not
                // supported", and any invented ticket is answered "Online-Fix.Me
                // server rejected authentication". Only the values the platform
                // itself hands over pass. `custom` and `game` are for trying that out
                // by hand; the product leaves the game's own in place.
                if (_auth != "game" && !_auth.StartsWith("ticket:")) UsePlatformAuth();
                Say("auth game " + AuthDump(photon));
                if (_auth.StartsWith("ticket:")) {
                    UseCustomAuth(photon, _auth.Substring(7));
                }
                Set(photon, "NickName", "macSteam");
                // Photon explains itself in its own debug output, and that is where the
                // region list and the master's answers end up. It is switched on for this
                // attempt only, and its lines are copied out afterwards.
                object peer = Get(photon, "NetworkingClient", null);
                peer = peer == null ? null : Get(peer.GetType(), "LoadBalancingPeer", peer);
                if (peer != null) SetEnum(peer, "DebugOut", "ALL");
                Say("connecting");

                // A refusal within the first seconds of an engine can be the game still
                // settling rather than a wrong patch, so it is asked once more.
                string outcome = "";
                for (int attempt = 0; attempt < 2; attempt++) {
                    Invoke(photon, "ConnectUsingSettings", new object[0]);
                    outcome = Follow(photon, 45);
                    if (outcome.StartsWith("ok")) break;
                    if (outcome.Contains("timeout")) break;
                    if (!EarlyInEngine()) break;
                    Thread.Sleep(TimeSpan.FromSeconds(12));
                    if (IsOn(photon)) { outcome = "ok already-connected"; break; }
                }
                if (!outcome.StartsWith("ok")) { Say(outcome); return; }
                // Being let in is not yet playing: the game makes a lobby as soon as it
                // can, and a lobby is what a friend joins. It is asked for too, so the
                // answer covers the whole way in rather than the first door.
                outcome += " room=" + MakeRoom(photon);
                Say(outcome);
                Say("log " + string.Join(" | ", PhotonLogTail().ToArray()));

                // Leave it as found: a connection held open would block the player's own.
                Thread.Sleep(TimeSpan.FromSeconds(1));
                Invoke(photon, "Disconnect", new object[0]);
                // The player's own connection follows, so the settings are left alone.
                _keep = false;
                Say("done");
            } catch (Exception e) {
                Say("fail exception " + e.GetType().Name + ": " + e.Message);
            }
        }

        /// Whether the game's Steamworks is up, which is what a lobby needs first.
        static string ProbeValid() {
            try {
                Type client = FindType("Steamworks.SteamClient");
                object value = client == null ? null : Get(client, "IsValid", null);
                return value == null ? "no-type" : value.ToString();
            } catch (Exception e) { return e.GetType().Name + " " + e.Message; }
        }

        /// Creating a lobby through the game's own Steamworks, the call its Play button
        /// makes. Being unable to is what keeps a player in the menu.
        static string ProbeLobby() {
            try {
                Type matchmaking = FindType("Steamworks.SteamMatchmaking");
                if (matchmaking == null) return "no-type";
                MethodInfo create = null;
                foreach (MethodInfo method in matchmaking.GetMethods(
                             BindingFlags.Public | BindingFlags.Static)) {
                    if (method.Name == "CreateLobbyAsync") create = method;
                }
                if (create == null) return "no-method";
                ParameterInfo[] parameters = create.GetParameters();
                object[] args = new object[parameters.Length];
                // The first parameter is a value of an enum by another name (an int
                // under the hood), and Enum.Parse refuses a non-enum type.
                Type roomType = parameters[0].ParameterType;
                if (roomType.IsEnum) {
                    args[0] = Enum.Parse(roomType, "Public");
                } else {
                    args[0] = 1;  // Public
                }
                for (int i = 1; i < args.Length; i++) args[i] = 4;
                object task = create.Invoke(null, args);
                if (task == null) return "no-task";
                PropertyInfo isCompleted = task.GetType().GetProperty("IsCompleted");
                for (int i = 0; i < 200; i++) {
                    if (isCompleted != null && (bool)isCompleted.GetValue(task, null)) break;
                    Thread.Sleep(100);
                }
                object result = task.GetType().GetProperty("Result").GetValue(task, null);
                if (result == null) return "fail null-lobby";
                object id = Get(result.GetType(), "Id", result);
                return "ok lobby=" + (id == null ? "?" : id.ToString());
            } catch (Exception e) {
                Exception inner = e;
                while (inner.InnerException != null) inner = inner.InnerException;
                return "fail " + inner.GetType().Name + " " + inner.Message;
            }
        }

        /// The game's own lobby step: a lobby, then a room in it. What the room is
        /// called does not matter; that it can be made does.
        static string MakeRoom(Type photon) {
            try {
                MethodInfo join = photon.GetMethod("JoinLobby",
                    new[] { FindType("Photon.Realtime.TypedLobby") });
                if (join != null) {
                    join.Invoke(null, new object[] { null });
                    if (!WaitFor(photon, "InLobby", 10)) return "fail lobby-timeout";
                    Say("lobby joined");
                }
                Type options = FindType("Photon.Realtime.RoomOptions");
                if (options == null) return "fail no-room-options";
                // CreateRoom(string, RoomOptions, TypedLobby, string[]): only the name is
                // given, so the rest are nulls and the defaults apply.
                MethodInfo create = null;
                foreach (MethodInfo method in photon.GetMethods(BindingFlags.Public | BindingFlags.Static)) {
                    if (method.Name == "CreateRoom" && method.GetParameters().Length == 4) {
                        create = method;
                        break;
                    }
                }
                if (create == null) return "fail no-create-room";
                create.Invoke(null, new object[] { "macSteam", Activator.CreateInstance(options),
                                                   null, null });
                // Only changes are written: the state is polled and each different
                // reading becomes a line, which keeps the log readable while still
                // showing what the server did with the room. Being *ever* in a room is
                // the answer; a game that leaves straight afterwards has still joined a
                // room the server made, and that is worth saying separately.
                bool joined = false;
                string seen = "";
                for (int i = 0; i < 150; i++) {
                    Thread.Sleep(100);
                    object client = Get(photon, "NetworkingClient", null);
                    Type clientType = client == null ? null : client.GetType();
                    object peer = clientType == null ? null : Get(clientType, "LoadBalancingPeer", client);
                    object inRoom = Get(photon, "InRoom", null);
                    string now = "peer=" + (peer == null ? "?" : (Get(peer.GetType(), "PeerState", peer) ?? "?"))
                        + " state=" + (clientType == null ? "?" : (Get(clientType, "State", client) ?? "?"))
                        + " inRoom=" + (inRoom ?? "?");
                    if (now != seen) { Say("room " + i + "00ms " + now); seen = now; }
                    if (inRoom is bool && (bool)inRoom) { joined = true; continue; }
                    if (joined) return "ok room=made then-left";
                }
                if (joined) return "ok room=made";
                return "fail room-timeout " + Text(photon, "DisconnectedCause", "NetworkingClient", null);
            } catch (Exception e) { return "fail " + e.GetType().Name + " " + e.Message; }
        }

        /// Waits for a bool property to read true.
        static bool WaitFor(Type type, string name, int seconds) {
            for (int i = 0; i < seconds * 10; i++) {
                object value = Get(type, name, null);
                if (value is bool && (bool)value) return true;
                Thread.Sleep(100);
            }
            return false;
        }

        /// Gives the client Custom auth values. The type is read from the assembly rather
        /// than assumed, and the user id is ours: their master only needs a name.
        static void UseCustomAuth(Type photon, string ticket) {
            try {
                Type values = null;
                foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                    values = assembly.GetType("Photon.Realtime.AuthenticationValues", false);
                    if (values != null) break;
                }
                if (values == null) { Say("auth no-type"); return; }
                object auth = Activator.CreateInstance(values);
                SetOn(auth, "UserId", "macSteam");
                SetEnum(auth, "AuthType", "Custom");
                if (ticket != null && ticket.Length > 0) {
                    MethodInfo add = values.GetMethod("AddAuthParameter",
                        new[] { typeof(string), typeof(string) });
                    if (add != null) add.Invoke(auth, new object[] { "ticket", ticket });
                }
                Set(photon, "AuthValues", auth);
                Say("auth custom user=macSteam ticket=" + (ticket == null ? "-" : ticket));
            } catch (Exception e) { Say("auth " + e.GetType().Name); }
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
                string appId = "";
                string auth = "";
                string lobbyRegion = "";
                int newline = rest.IndexOf('\n');
                if (newline >= 0) {
                    string extra = rest.Substring(newline + 1);
                    rest = rest.Substring(0, newline).Trim();
                    extra = extra.Replace("\r", "");
                    int second = extra.IndexOf('\n');
                    region = (second < 0 ? extra : extra.Substring(0, second)).Trim();
                    string third = second < 0 ? "" : extra.Substring(second + 1);
                    int thirdBreak = third.IndexOf('\n');
                    appId = (thirdBreak < 0 ? third : third.Substring(0, thirdBreak)).Trim();
                    string fourth = thirdBreak < 0 ? "" : third.Substring(thirdBreak + 1);
                    int fourthBreak = fourth.IndexOf('\n');
                    auth = (fourthBreak < 0 ? fourth : fourth.Substring(0, fourthBreak)).Trim();
                    lobbyRegion = fourthBreak < 0 ? "" : fourth.Substring(fourthBreak + 1).Trim();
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
                Say("dump before " + Dump(app));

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
                // with `InvalidRegion`, so it is asked for by name — and their master
                // names its regions after the app its client authenticates, so when the
                // file does not name one, the app id is the region.
                if (region.Length == 0) {
                    string current = Get(app.GetType(), "AppIdRealtime", app) as string;
                    region = appId.Length > 0 ? appId : (current ?? "");
                }
                SetOn(app, "FixedRegion", region);
                // Their master names its regions after the game's own app id, so the app
                // id it authenticates is that same id, not OnlineFix's shared one.
                if (appId.Length > 0) SetOn(app, "AppIdRealtime", appId);
                _auth = auth;
                Say("auth from file '" + auth + "'");
                Say("master " + host + ":" + port + " region=" + region);
                Say("dump after " + Dump(app));
                // Photon explains itself at this level, and the game's own log is then
                // diagnosable from a single ordinary launch. It is set on the settings,
                // which the client copies on every connect, rather than on the client
                // the game throws away and makes again.
                SetEnum(app, "NetworkLogging", "ALL");
                // Their gameservers take the ticket once, in the connect, and never a
                // second authenticate: 'Auth' authenticates again on the game server and
                // is dropped the moment it is connected.
                if (Has("authonce")) {
                    SetEnum(app, "AuthMode", "AuthOnce");
                    object early = Get(photon, "NetworkingClient", null);
                    if (early != null) SetEnum(early, "AuthMode", "AuthOnce");
                    Say("authonce app=" + (Get(app.GetType(), "AuthMode", app) ?? "?")
                        + " client=" + (early == null ? "?" : (Get(early.GetType(), "AuthMode", early) ?? "?")));
                }
                // The lobby the game makes carries a region name, and it is what a
                // gameserver is chosen by. Its own field is the one that fills it.
                if (lobbyRegion.Length > 0) { _lobbyRegion = lobbyRegion; SetLobbyRegion(lobbyRegion); }
                RaiseUpdateLimit(photon);
                Say("probe steam-valid placeholder");
                Keep(photon, host, port, region, appId);
            } catch (Exception e) {
                Say("fail master " + e.GetType().Name);
            }
        }

        /// Lets the game fill in its own auth values, exactly as its lobby screen would:
        /// the platform hands over a user id and a ticket, and the patched enum reads it
        /// as custom auth.
        static void UsePlatformAuth() {
            try {
                Type manager = FindType("Platforms.PlatformManager");
                if (manager == null) { Say("platform no-type"); return; }
                FieldInfo field = manager.GetField("instance",
                    BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static);
                object instance = field == null ? null : field.GetValue(null);
                if (instance == null) { Say("platform no-instance"); return; }
                MethodInfo method = manager.GetMethod("SetPhotonAuthTicket",
                    BindingFlags.Public | BindingFlags.Instance);
                if (method == null) { Say("platform no-method"); return; }
                method.Invoke(instance, null);
                Say("platform ticket set");
            } catch (Exception e) { Say("platform " + e.GetType().Name + " " + e.Message); }
        }

        static Type FindType(string fullName) {
            foreach (Assembly assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                try {
                    Type type = assembly.GetType(fullName, false);
                    if (type != null) return type;
                } catch { }
            }
            return null;
        }

        /// The auth values the game has set up, if any: what its own connect would send.
        /// True when a marker file is really beside the game.
        ///
        /// `File.Exists` answers yes for names that are not there at all under this
        /// Wine build (it said every marker existed while the folder listing showed
        /// three files), so the folder is listed and the names are compared.
        static bool Has(string name) {
            try {
                string[] found = Directory.GetFiles(_folder, "macsteam-autopilot.*");
                foreach (string one in found) {
                    if (String.Equals(Path.GetFileName(one),
                                      "macsteam-autopilot." + name,
                                      StringComparison.OrdinalIgnoreCase)) return true;
                }
            } catch { }
            return false;
        }

        /// A file's text, or null when it is not there. Reading it is the honest test
        /// on this Wine build, where a name that does not exist still answers
        /// `File.Exists` with true.
        static string Read(string path) {
            try { return File.ReadAllText(path); } catch { return null; }
        }

        /// Which hand-written markers this run can see, so a marker left behind by an
        /// earlier experiment cannot silently change what a run does.
        static string Flags() {
            string[] names = { "authonce", "nowatch", "probe", "on" };
            string said = "";
            foreach (string name in names) {
                if (Has(name)) said += (said.Length > 0 ? "," : "") + name;
            }
            return said.Length == 0 ? "-" : said;
        }

        static string AuthDump(Type photon) {
            try {
                object values = Get(photon, "AuthValues", null);
                if (values == null) return "none";
                Type type = values.GetType();
                object parameter = Get(type, "AuthParameter", values);
                object token = Get(type, "Token", values);
                return "type=" + (Get(type, "AuthType", values) ?? "?")
                    + " user=" + (Get(type, "UserId", values) ?? "-")
                    + " param=" + Size(parameter)
                    + " token=" + Size(token);
            } catch (Exception e) { return "?" + e.GetType().Name; }
        }

        /// What an auth value looks like without dumping it: bytes and lists say how
        /// long they are, everything else says what it is.
        static string Size(object value) {
            if (value == null) return "-";
            byte[] bytes = value as byte[];
            if (bytes != null) return bytes.Length.ToString();
            string text = value as string;
            if (text != null) return "s" + text.Length;
            System.Collections.IDictionary map = value as System.Collections.IDictionary;
            if (map != null) return "m" + map.Count;
            System.Collections.ICollection list = value as System.Collections.ICollection;
            if (list != null) return "c" + list.Count;
            return "o";
        }

        /// The lines the game's own log wrote during this attempt. Unity keeps one log
        /// per game under `LocalLow`, beside the prefix's `Roaming` folder.
        static List<string> PhotonLogTail() {
            var found = new List<string>();
            try {
                string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string low = Path.GetFullPath(Path.Combine(local, "..", "LocalLow"));
                if (!Directory.Exists(low)) return found;
                string newest = null;
                DateTime when = DateTime.MinValue;
                foreach (string file in Directory.GetFiles(low, "Player.log", SearchOption.AllDirectories)) {
                    DateTime stamp = File.GetLastWriteTimeUtc(file);
                    if (stamp <= when) continue;
                    when = stamp;
                    newest = file;
                }
                if (newest == null) return found;
                string[] lines;
                using (var stream = new FileStream(newest, FileMode.Open, FileAccess.Read,
                                                   FileShare.ReadWrite)) {
                    using (var reader = new StreamReader(stream)) {
                        lines = reader.ReadToEnd().Split(new[] { '\n' },
                                                         StringSplitOptions.RemoveEmptyEntries);
                    }
                }
                int from = Math.Max(0, lines.Length - 80);
                for (int i = from; i < lines.Length; i++) {
                    string line = lines[i].Trim();
                    if (line.Length == 0 || line.Length > 160) continue;
                    string lower = line.ToLowerInvariant();
                    if (lower.Contains("photon") || lower.Contains("region")
                        || lower.Contains("authentic") || lower.Contains("master")
                        || lower.Contains("disconnect")) {
                        found.Add(line);
                    }
                }
            } catch { }
            return found;
        }

        /// Every field of the settings as the client would see them. What the client
        /// sends is decided by these, so guessing at any of them wastes a launch.
        static string Dump(object target) {
            var parts = new List<string>();
            try {
                foreach (FieldInfo field in target.GetType().GetFields(
                             BindingFlags.Public | BindingFlags.Instance)) {
                    object value;
                    try { value = field.GetValue(target); } catch { continue; }
                    string text = value == null ? "null" : value.ToString();
                    if (text.Length > 48) text = text.Substring(0, 48);
                    parts.Add(field.Name + "=" + text);
                }
            } catch { }
            return string.Join(" ", parts.ToArray());
        }

        /// Photon's `ServerPortOverrides` is emptied as fast as the game fills it.
        ///
        /// `DataDirector.PhotonSetAppId` sets it to `AlternativeUdpPorts` whenever the
        /// settings' protocol is UDP, which rewrites the game server's own port to
        /// 27000-27002. OnlineFix's game servers answer on the port their master hands
        /// out (5101); on the alternative one nothing answers, the client retries twice
        /// and drops the connection a second later.
        static void ClearPortOverrides(Type photon, int port) {
            try {
                Type definition = FindType("Photon.Realtime.PhotonPortDefinition");
                if (definition == null) return;
                // The source they are copied from, not only the copy. The game's own
                // `PhotonSetAppId` does `ServerPortOverrides = AlternativeUdpPorts` on
                // every connect whenever the protocol is UDP, so a name server port of
                // 27000 is put back the moment the game connects again — and their
                // master answers on 5058 only, so that second attempt is refused and
                // the game shows the refusal as "Exception". Photon ships the
                // alternative set as 27000/27001/27002, so it is pointed at their
                // port instead; the master and game-server ports stay zero, which is
                // what makes the client use the ones their master hands out.
                FieldInfo alternative = definition.GetField("AlternativeUdpPorts",
                    BindingFlags.Public | BindingFlags.Static);
                if (alternative != null) {
                    object current = alternative.GetValue(null);
                    object name = current == null ? null
                        : Get(definition, "NameServerPort", current);
                    if (!(name is ushort) || (ushort)name != port) {
                        object fresh = Activator.CreateInstance(definition);
                        SetOn(fresh, "NameServerPort", (ushort)port);
                        alternative.SetValue(null, fresh);
                        Say("alternative ports " + port + "/0/0 (was " + (name ?? "?") + ")");
                    }
                }
                object overrides = Get(photon, "ServerPortOverrides", null);
                if (overrides == null) return;
                object inUse = Get(definition, "GameServerPort", overrides);
                if (inUse is ushort && (ushort)inUse == 0) return;
                Set(photon, "ServerPortOverrides", Activator.CreateInstance(definition));
                Say("port overrides cleared (game server was " + inUse + ")");
            } catch (Exception e) { Say("ports " + e.GetType().Name); }
        }

        static bool NonZero(object port) { return port is ushort && (ushort)port != 0; }

        /// `DataDirector.networkRegion`: the region the game writes into the lobby it
        /// makes and into the settings just before it connects.
        static void SetLobbyRegion(string region) {
            try {
                Type director = FindType("DataDirector");
                if (director == null) { Say("lobby-region no-type"); return; }
                object instance = Get(director, "instance", null);
                if (instance == null) { Say("lobby-region no-instance"); return; }
                FieldInfo field = director.GetField("networkRegion",
                    BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                if (field == null) { Say("lobby-region no-field"); return; }
                if (region.Equals(field.GetValue(instance) as string)) return;
                field.SetValue(instance, region);
                Say("lobby-region " + region + " now '" + field.GetValue(instance) + "'");
            } catch (Exception e) { Say("lobby-region " + e.GetType().Name); }
        }

        /// Their address has to *stay* set. The game rewrites `Server` and `Port` from
        /// its own debug panel every time it goes online (`DataDirector.PhotonSetAppId`),
        /// always to nothing and zero, so a setting written once is wiped the moment a
        /// player presses Play. Input for it is a field that is empty by default, not a
        /// literal that could be patched, so it is simply put back as often as it is
        /// taken: 300 ms is far less than a connection takes.
        static bool _keep;
        static void Keep(Type photon, string host, int port, string region, string appId) {
            if (Has("nowatch")) {
                Say("watch off");
                return;
            }
            _keep = true;
            var thread = new Thread(delegate() {
                for (int i = 0; i < 3000 && _keep; i++) {
                    Thread.Sleep(120);
                    try { Reapply(photon, host, port, region, appId); } catch { }
                }
            });
            thread.IsBackground = true;
            thread.Start();
        }

        static void Reapply(Type photon, string host, int port, string region, string appId) {
            object settings = ServerSettings(photon);
            if (settings == null) return;
            object app = Get(settings.GetType(), "AppSettings", settings);
            if (app == null) return;
            Type type = app.GetType();
            string before = (Get(type, "Server", app) as string) ?? "";
            string beforeApp = (Get(type, "AppIdRealtime", app) as string) ?? "";
            if (!host.Equals(before)) {
                SetOn(app, "Server", host);
                Say("re-set server (was '" + before + "') region=" + region + " app='" + beforeApp + "'");
            }
            object currentPort = Get(type, "Port", app);
            if (!(currentPort is int) || (int)currentPort != port) SetOn(app, "Port", port);
            if (!region.Equals(Get(type, "FixedRegion", app) as string)) {
                SetOn(app, "FixedRegion", region);
            }
            // The lobby the game makes carries this, and a joiner reads the region
            // back out of it, so the game's own field has to say it too.
            if (region.Length > 0
                && !region.Equals(Get(type, "FixedRegion", app) as string)) {
                SetOn(app, "FixedRegion", region);
            }
            object nameServer = Get(type, "UseNameServer", app);
            if (!(nameServer is bool) || !(bool)nameServer) SetOn(app, "UseNameServer", true);
            // The game also puts its own app ids back, which exist on Photon's network
            // but not on theirs.
            if (appId.Length > 0 && !appId.Equals(beforeApp)) SetOn(app, "AppIdRealtime", appId);
            // The game clears it, so it is put back as often as it is taken.
            if (_lobbyRegion.Length > 0) SetLobbyRegion(_lobbyRegion);
            ClearPortOverrides(photon, port);
            EnforceAuth(photon);
        }

        /// Their plugin hooks `LoadBalancingPeer.OpAuthenticate` and forces
        /// `authValues.AuthType` to Custom as the request is built, so no client of
        /// theirs can ever ask to be authenticated as Steam. The equivalent here is the
        /// value the request reads: the game fills it when the player opens the online
        /// screen, and Photon reads it a second or two later, so the same watch that
        /// keeps `Server` set keeps this set too.
        ///
        /// This is the belt to the on-disk enum patch's braces. Whichever of the two the
        /// game allows, the client asks for custom auth; a client that asks as Steam is
        /// answered `CustomAuthenticationFailed` by their master, because it has no
        /// Steam app to check the ticket against.
        static void EnforceAuth(Type photon) {
            try {
                object values = Get(photon, "AuthValues", null);
                if (values == null) {
                    object client = Get(photon, "NetworkingClient", null);
                    if (client == null) return;
                    values = Get(client.GetType(), "AuthValues", client);
                }
                if (values == null) return;
                Type type = values.GetType();
                FieldInfo field = type.GetField("AuthType",
                    BindingFlags.Public | BindingFlags.Instance);
                if (field == null) {
                    field = type.GetField("authType",
                        BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                }
                if (field == null) return;
                string wanted = Custom(field.FieldType);
                if (wanted == null) return;
                object current = field.GetValue(values);
                if (current != null && current.ToString() == wanted) return;
                field.SetValue(values, Enum.Parse(field.FieldType, wanted, true));
                Say("auth type set (was '" + (current == null ? "?" : current.ToString()) + "')");
            } catch (Exception e) { Say("auth " + e.GetType().Name); }
        }

        /// The name their enum uses for custom auth. Photon numbers it 0 in the builds
        /// these games ship (`Custom = 0, Steam = 1, … None = 255`), so it is read by
        /// name rather than written as a number.
        static string Custom(Type type) {
            try {
                foreach (string name in Enum.GetNames(type)) {
                    if (name.Equals("Custom", StringComparison.OrdinalIgnoreCase)) return name;
                }
            } catch { }
            return null;
        }

        /// Their plugin raises `PhotonNetwork.ObjectsInOneUpdate` to 10 from the game's
        /// own app-id setter. PUN batches the room's objects into one update, and the
        /// default is low enough that a lobby created here arrives incomplete: the
        /// player sees a room with nobody in it, or a join that leaves again.
        static void RaiseUpdateLimit(Type photon) {
            try {
                object current = Get(photon, "ObjectsInOneUpdate", null);
                if (current is int && (int)current >= 10) return;
                Set(photon, "ObjectsInOneUpdate", 10);
                Say("objects-in-update 10 (was " + (current ?? "?") + ")");
            } catch (Exception e) { Say("objects " + e.GetType().Name); }
        }

        /// How long the engine has to have been running before Photon is touched, in
        /// seconds since the application started. R.E.P.O. and its kind spend a minute
        /// on shaders with a cold cache, and a connect during that is refused.
        static readonly TimeSpan Settle = TimeSpan.FromSeconds(25);
        static readonly TimeSpan SettleWarm = TimeSpan.FromSeconds(8);

        /// Waits on the game's own clock rather than on a guess: a fixed sleep either
        /// wastes time on a warm start or connects too early on a cold one.
        static void WaitForEngine() {
            bool warm = Has("warm");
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
