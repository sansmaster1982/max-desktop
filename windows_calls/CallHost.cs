// Windows x64, .NET Framework. One disposable WebView2 controller per call.
// All signaling stays on the inherited pipes. No URLs, tokens or user data
// in argv, window titles, diagnostics or console logs.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Packet = System.Collections.Generic.Dictionary<string, object>;
using Context = Microsoft.Web.WebView2.Core.CoreWebView2WebResourceContext;

internal sealed class CallHost
{
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int kind);

    // A 4 MiB pinned JS file encoded as base64 fits in one asset packet.
    const int MaxPacket = 6 * 1024 * 1024;
    const string Origin = "https://maxim-call.invalid";
    const string Entry = Origin + "/index.html";
    readonly Dictionary<string, byte[]> assets = new Dictionary<string, byte[]>();
    static readonly HashSet<string> Files = new HashSet<string> {
        "index.html", "adapter.js", "main.mjs", "session.mjs",
        "vendor/C5-Rnmn1.js", "vendor/BgEk880G.js"
    };
    readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = MaxPacket, RecursionLimit = 32 };
    readonly StreamWriter output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) {
        AutoFlush = true, NewLine = "\n"
    };
    readonly Form dispatcher = new Form {
        Text = "MAXIM", Opacity = 0, ShowInTaskbar = false, BackColor = Color.FromArgb(13, 20, 36),
        StartPosition = FormStartPosition.CenterScreen,
        ClientSize = new Size(780, 600), MinimumSize = new Size(360, 400)
    };
    readonly HashSet<string> allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    readonly string gateKey = Guid.NewGuid().ToString("N");
    readonly Queue<Prompt> prompts = new Queue<Prompt>();
    CoreWebView2Environment environment;
    CoreWebView2Controller controller;
    CoreWebView2 page;
    bool initialized, check, access, video, armed, navigated, stopping, closing;
    int serial;

    [STAThread]
    static int Main(string[] args)
    {
        if (args.Length != 0) return 2;
        try {
            SetProcessDpiAwarenessContext(new IntPtr(-4));
            var host = new CallHost();
            Application.ThreadException += delegate { host.Fail("renderer"); };
            host.dispatcher.Shown += delegate {
                new Thread(host.ReadCommands) { IsBackground = true }.Start();
            };
            host.dispatcher.Resize += delegate { host.Resize(); };
            host.dispatcher.Move += delegate { host.Resize(); };
            host.dispatcher.FormClosing += host.RequestClose;
            Application.Run(host.dispatcher);
            host.dispatcher.Dispose();
            host.output.Dispose();
            return 0;
        } catch { return 1; }
    }

    void ReadCommands()
    {
        try {
            // Dart uses a Windows pipe, not a console. Framework Console input
            // can stall after reading the first buffered batch on this pipe.
            using (var handle = new Microsoft.Win32.SafeHandles.SafeFileHandle(GetStdHandle(-10), false))
            using (var pipe = new FileStream(handle, FileAccess.Read, 4096, false))
            using (var input = new StreamReader(pipe, new UTF8Encoding(false, true))) {
                string line;
                while ((line = input.ReadLine()) != null && line.Length <= MaxPacket)
                    dispatcher.BeginInvoke(new Action<string>(Receive), line);
            }
        } catch { }
        try { dispatcher.BeginInvoke(new Action(Stop)); } catch { }
    }

    void Emit(object message)
    {
        if (stopping) return;
        try { output.WriteLine(json.Serialize(message)); }
        catch { Stop(); }
    }

    void Fail(string code)
    {
        if (stopping) return;
        Emit(new { type = "error", code = code });
        Stop();
    }

    void Stop()
    {
        if (stopping) return;
        stopping = true;
        armed = false;
        try { DenyPending(); } catch { }
        if (controller != null && environment != null) {
            // WebView2 can still be writing profile files after Close returns.
            // Keep pumping messages until it releases the isolated user folder.
            try {
                var timer = new System.Windows.Forms.Timer { Interval = 3000 };
                timer.Tick += delegate { timer.Dispose(); Application.ExitThread(); };
                environment.BrowserProcessExited += delegate {
                    timer.Dispose();
                    Application.ExitThread();
                };
                timer.Start();
                controller.Close();
                return;
            } catch { }
        }
        Application.ExitThread();
    }

    void RequestClose(object sender, FormClosingEventArgs e)
    {
        if (stopping) return;
        if (e.CloseReason != CloseReason.UserClosing || !armed || access || page == null) {
            Emit(new { type = "closed" });
            Stop();
            return;
        }
        // The X button must use the same stopTracks + hangup flow as the page.
        e.Cancel = true;
        if (closing) return;
        closing = true;
        DenyPending();
        page.PostWebMessageAsJson("{\"type\":\"__maxClose\"}");
        var timer = new System.Windows.Forms.Timer { Interval = 7000 };
        timer.Tick += delegate { timer.Dispose(); Fail("renderer"); };
        timer.Start();
    }

    void Resize()
    {
        if (controller == null || stopping) return;
        controller.Bounds = dispatcher.ClientRectangle;
        controller.NotifyParentWindowPositionChanged();
    }

    async void Receive(string line)
    {
        if (stopping) return;
        try {
            var packet = json.Deserialize<Packet>(line);
            switch ((string)packet["type"]) {
                case "asset":
                    var name = (string)packet["name"];
                    if (initialized || !Files.Contains(name)) throw new InvalidDataException();
                    var bytes = Convert.FromBase64String((string)packet["base64"]);
                    if (bytes.Length == 0 || bytes.Length > 4 * 1024 * 1024) throw new InvalidDataException();
                    assets.Add(Origin + "/" + name, bytes);
                    break;
                case "init":
                    if (initialized || assets.Count != Files.Count) throw new InvalidDataException();
                    initialized = true;
                    check = (bool)packet["check"];
                    access = (bool)packet["access"];
                    video = (bool)packet["video"];
                    string language = (string)packet["language"];
                    if (!System.Text.RegularExpressions.Regex.IsMatch(language, @"\A[a-z]{2}\z"))
                        throw new InvalidDataException();
                    string profile = (string)packet["profile"];
                    if (!Path.IsPathRooted(profile) || profile.StartsWith(@"\\")) throw new InvalidDataException();
                    if (!check) {
                        dispatcher.ShowInTaskbar = true;
                        dispatcher.Opacity = 1;
                    }
                    var opts = new CoreWebView2EnvironmentOptions();
                    opts.AdditionalBrowserArguments = "--autoplay-policy=no-user-gesture-required --disable-background-networking";
                    var env = await CoreWebView2Environment.CreateAsync(null, profile, opts);
                    if (stopping) return;
                    var config = env.CreateCoreWebView2ControllerOptions();
                    config.IsInPrivateModeEnabled = true;
                    controller = await env.CreateCoreWebView2ControllerAsync(dispatcher.Handle, config);
                    if (stopping) { controller.Close(); return; }
                    page = controller.CoreWebView2;
                    environment = env;
                    Configure(env);
                    Resize();
                    if (stopping) return;
                    controller.IsVisible = true;
                    await page.AddScriptToExecuteOnDocumentCreatedAsync(TransportGuard.Replace("GATE_KEY", gateKey).Replace("UI_LANG", language));
                    if (!stopping) page.Navigate(Entry);
                    break;
                case "resize":
                    Resize();
                    break;
                case "gate":
                    armed = initialized && !check && (bool)packet["armed"];
                    allowed.Clear();
                    if (armed) {
                        foreach (string candidate in (System.Collections.IEnumerable)packet["origins"]) {
                            var endpoint = new Uri(candidate, UriKind.Absolute);
                            if ((endpoint.Scheme == "https" || endpoint.Scheme == "wss") &&
                                endpoint.UserInfo == "" && endpoint.GetLeftPart(UriPartial.Authority) == candidate)
                                allowed.Add(candidate);
                        }
                    } else DenyPending();
                    if (page != null && page.Source == Entry)
                        page.PostWebMessageAsJson(json.Serialize(new { type = "__maxGate", key = gateKey, origins = allowed }));
                    break;
                case "permission":
                    if (prompts.Count > 0 && prompts.Peek().Id == (int)packet["id"]) {
                        CompletePrompt(armed && (bool)packet["allow"]);
                        AskNext();
                    }
                    break;
                case "post":
                    if (page != null && page.Source == Entry)
                        page.PostWebMessageAsJson(json.Serialize(packet["data"]));
                    break;
                case "close":
                    Stop();
                    break;
                default:
                    throw new InvalidDataException();
            }
        } catch (WebView2RuntimeNotFoundException) { Fail("runtime"); }
        catch { Fail(navigated ? "renderer" : "startup"); }
    }

    void Configure(CoreWebView2Environment env)
    {
        var settings = page.Settings;
        settings.AreDefaultContextMenusEnabled = false;
        settings.AreDefaultScriptDialogsEnabled = false;
        settings.AreDevToolsEnabled = false;
        settings.AreHostObjectsAllowed = false;
        settings.AreBrowserAcceleratorKeysEnabled = false;
        settings.IsStatusBarEnabled = false;
        settings.IsZoomControlEnabled = false;
        settings.IsWebMessageEnabled = true;
        page.IsMuted = check || access;
        page.NewWindowRequested += (s, e) => e.Handled = true;
        page.DownloadStarting += (s, e) => e.Cancel = true;
        page.LaunchingExternalUriScheme += (s, e) => e.Cancel = true;
        page.FrameNavigationStarting += (s, e) => e.Cancel = true;
        page.NavigationStarting += (s, e) => {
            e.Cancel = navigated || e.Uri != Entry;
            if (!e.Cancel) navigated = true;
        };
        page.NavigationCompleted += (s, e) => {
            if (!e.IsSuccess && e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                dispatcher.BeginInvoke(new Action(() => Fail("startup")));
        };
        page.ProcessFailed += (s, e) => dispatcher.BeginInvoke(new Action(() => Fail("renderer")));
        page.AddWebResourceRequestedFilter("*", Context.All, CoreWebView2WebResourceRequestSourceKinds.All);
        page.WebResourceRequested += (s, e) => {
            byte[] content;
            if (e.Request.Method == "GET" && assets.TryGetValue(e.Request.Uri, out content)) {
                var mime = e.Request.Uri == Entry ? "text/html" : "text/javascript";
                var media = check || access ? "()" : "(self)";
                var connect = check ? "'none'" : (access ? "https:" : "https: wss:");
                var headers = "Content-Type: " + mime + "; charset=utf-8\r\nCache-Control: no-store\r\n" +
                    "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n" +
                    "Cross-Origin-Resource-Policy: same-origin\r\n" +
                    "Permissions-Policy: geolocation=(), microphone=" + media + ", camera=" + (video ? media : "()") +
                    "\r\nContent-Security-Policy: default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; " +
                    "style-src 'unsafe-inline'; media-src blob: 'self'; worker-src blob: 'self'; " +
                    "img-src 'self' data: blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; " +
                    "connect-src " + connect;
                e.Response = env.CreateWebResourceResponse(new MemoryStream(content, false), 200, "OK", headers);
            } else if (!CanFetch(e.Request.Uri, e.ResourceContext))
                e.Response = env.CreateWebResourceResponse(null, 403, "Forbidden", "Cache-Control: no-store");
        };
        page.PermissionRequested += PermissionRequested;
        page.WebMessageReceived += (s, e) => {
            if (e.Source != Entry || page.Source != Entry || stopping) return;
            string raw = e.WebMessageAsJson;
            if (raw.Length > MaxPacket || !raw.StartsWith("{")) return;
            try { Emit(new { type = "message", data = json.Deserialize<Packet>(raw) }); }
            catch { Fail("renderer"); }
        };
    }

    bool CanFetch(string url, Context kind)
    {
        if (url.StartsWith("blob:" + Origin + "/", StringComparison.Ordinal) ||
            (kind == Context.Image && url.StartsWith("data:image/", StringComparison.Ordinal))) return true;
        if (!armed || (kind != Context.Fetch && kind != Context.XmlHttpRequest &&
                       kind != Context.Websocket && kind != Context.EventSource && kind != Context.Other)) return false;
        Uri uri;
        return Uri.TryCreate(url, UriKind.Absolute, out uri) && uri.UserInfo == "" &&
               (uri.Scheme == "https" || uri.Scheme == "wss") && allowed.Contains(uri.GetLeftPart(UriPartial.Authority));
    }

    sealed class Prompt
    {
        public int Id;
        public string Device;
        public CoreWebView2PermissionRequestedEventArgs Request;
        public CoreWebView2Deferral Deferral;
    }

    void PermissionRequested(object sender, CoreWebView2PermissionRequestedEventArgs request)
    {
        request.SavesInProfile = false;
        request.State = CoreWebView2PermissionState.Deny;
        if (!armed || check || access || closing || stopping || page.Source != Entry || prompts.Count >= 2 ||
            (request.Uri != Entry && request.Uri.TrimEnd('/') != Origin)) return;
        string device;
        switch (request.PermissionKind) {
            case CoreWebView2PermissionKind.Microphone: device = "microphone"; break;
            case CoreWebView2PermissionKind.Camera: if (!video) return; device = "camera"; break;
            default: return;
        }
        prompts.Enqueue(new Prompt { Id = ++serial, Request = request, Deferral = request.GetDeferral(), Device = device });
        if (prompts.Count == 1) AskNext();
    }

    void AskNext()
    {
        if (prompts.Count == 0) return;
        var ask = prompts.Peek();
        Emit(new { type = "permission", id = ask.Id, device = ask.Device });
    }

    void CompletePrompt(bool allow)
    {
        var ask = prompts.Dequeue();
        try {
            if (allow && armed && !check && !stopping && page.Source == Entry)
                ask.Request.State = CoreWebView2PermissionState.Allow;
        } finally { ask.Deferral.Complete(); }
    }

    void DenyPending()
    {
        while (prompts.Count > 0) CompletePrompt(false);
    }

    // WebSocket and WebTransport handshakes are not ordinary HTTP fetches.
    // Apply the same host-supplied origin set before opening either transport.
    const string TransportGuard = @"
(() => {
  let allowed = new Set();
  chrome.webview.addEventListener('message', e => {
    if (e.data?.type !== '__maxGate' || e.data.key !== 'GATE_KEY') return;
    allowed = new Set(e.data.origins);
    e.stopImmediatePropagation?.();
  });
  window.MaximNative = {
    uiLanguage: 'UI_LANG',
    postMessage(raw) { chrome.webview.postMessage(JSON.parse(raw)); }
  };
  chrome.webview.addEventListener('message', e => {
    if (e.data?.type === '__maxClose') {
      document.getElementById('end')?.click();
    } else if (e.data?.type !== '__maxGate') {
      window.maximReceive?.(JSON.stringify(e.data));
    }
  });
  for (const [name, protocol] of [['WebSocket','wss:'],['WebTransport','https:']]) {
    const Native = window[name];
    if (!Native) continue;
    window[name] = new Proxy(Native, {
      construct(target, args, ctor) {
        const url = new URL(args[0], location.href);
        if (url.protocol !== protocol || url.username || url.password || !allowed.has(url.origin))
          throw new DOMException('Call transport not allowed', 'SecurityError');
        args[0] = url.href;
        return Reflect.construct(target, args, ctor);
      }
    });
  }
})();";
}
