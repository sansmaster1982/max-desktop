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
    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr hwnd, out Rect bounds);
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr context);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int kind);

    const int MaxPacket = 4194304;
    readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = MaxPacket, RecursionLimit = 32 };
    readonly StreamWriter output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) {
        AutoFlush = true, NewLine = "\n"
    };
    readonly Control dispatcher = new Control();
    readonly HashSet<string> allowed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    readonly string gateKey = Guid.NewGuid().ToString("N");
    readonly Queue<Prompt> prompts = new Queue<Prompt>();
    IntPtr parent;
    CoreWebView2Controller controller;
    CoreWebView2 page;
    string entry, origin;
    bool check, armed, navigated, stopping;
    int serial;

    [STAThread]
    static int Main(string[] args)
    {
        long handle;
        if (args.Length != 1 || !long.TryParse(args[0], out handle) || handle <= 0) return 2;
        try {
            SetProcessDpiAwarenessContext(new IntPtr(-4)); // match the per-monitor Qt parent
            var host = new CallHost { parent = new IntPtr(handle) };
            Application.ThreadException += delegate { host.Fail("renderer"); };
            host.dispatcher.CreateControl();
            new Thread(host.ReadCommands) { IsBackground = true }.Start();
            Application.Run();
            host.dispatcher.Dispose();
            host.output.Dispose();
            return 0;
        } catch { return 1; }
    }

    void ReadCommands()
    {
        try {
            // Qt uses a Windows pipe, not a console. Framework Console input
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
        try { if (controller != null) controller.Close(); } catch { }
        Application.ExitThread();
    }

    void Resize()
    {
        Rect rect;
        if (!GetClientRect(parent, out rect)) { Stop(); return; }
        if (controller == null) return;
        controller.Bounds = new Rectangle(0, 0, Math.Max(1, rect.Right), Math.Max(1, rect.Bottom));
        controller.NotifyParentWindowPositionChanged();
    }

    async void Receive(string line)
    {
        if (stopping) return;
        try {
            var packet = json.Deserialize<Packet>(line);
            switch ((string)packet["type"]) {
                case "init":
                    if (entry != null) throw new InvalidDataException();
                    entry = (string)packet["url"];
                    var uri = new Uri(entry, UriKind.Absolute);
                    origin = uri.GetLeftPart(UriPartial.Authority);
                    if (uri.Scheme != "http" || uri.Host != "127.0.0.1" || uri.UserInfo != "" ||
                        entry != origin + "/index.html") throw new InvalidDataException();
                    check = (bool)packet["check"];
                    string profile = (string)packet["profile"];
                    if (!Path.IsPathRooted(profile) || profile.StartsWith(@"\\")) throw new InvalidDataException();
                    var opts = new CoreWebView2EnvironmentOptions();
                    opts.AdditionalBrowserArguments = "--autoplay-policy=no-user-gesture-required --disable-background-networking";
                    var env = await CoreWebView2Environment.CreateAsync(null, profile, opts);
                    if (stopping) return;
                    var config = env.CreateCoreWebView2ControllerOptions();
                    config.IsInPrivateModeEnabled = true;
                    controller = await env.CreateCoreWebView2ControllerAsync(parent, config);
                    if (stopping) { controller.Close(); return; }
                    page = controller.CoreWebView2;
                    Configure(env);
                    Resize();
                    if (stopping) return;
                    controller.IsVisible = true;
                    await page.AddScriptToExecuteOnDocumentCreatedAsync(TransportGuard.Replace("GATE_KEY", gateKey));
                    if (!stopping) page.Navigate(entry);
                    break;
                case "resize":
                    Resize();
                    break;
                case "gate":
                    armed = !check && (bool)packet["armed"];
                    allowed.Clear();
                    if (armed) {
                        foreach (string candidate in (System.Collections.IEnumerable)packet["origins"]) {
                            var endpoint = new Uri(candidate, UriKind.Absolute);
                            if ((endpoint.Scheme == "https" || endpoint.Scheme == "wss") &&
                                endpoint.UserInfo == "" && endpoint.GetLeftPart(UriPartial.Authority) == candidate)
                                allowed.Add(candidate);
                        }
                    } else DenyPending();
                    if (page != null && page.Source == entry)
                        page.PostWebMessageAsJson(json.Serialize(new { type = "__maxGate", key = gateKey, origins = allowed }));
                    break;
                case "permission":
                    if (prompts.Count > 0 && prompts.Peek().Id == (int)packet["id"]) {
                        CompletePrompt(armed && (bool)packet["allow"]);
                        AskNext();
                    }
                    break;
                case "post":
                    if (page != null && page.Source == entry)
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
        page.IsMuted = check;
        page.NewWindowRequested += (s, e) => e.Handled = true;
        page.DownloadStarting += (s, e) => e.Cancel = true;
        page.LaunchingExternalUriScheme += (s, e) => e.Cancel = true;
        page.FrameNavigationStarting += (s, e) => e.Cancel = true;
        page.NavigationStarting += (s, e) => {
            e.Cancel = navigated || e.Uri != entry;
            if (!e.Cancel) navigated = true;
        };
        page.NavigationCompleted += (s, e) => {
            if (!e.IsSuccess && e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                dispatcher.BeginInvoke(new Action(() => Fail("startup")));
        };
        page.ProcessFailed += (s, e) => dispatcher.BeginInvoke(new Action(() => Fail("renderer")));
        page.AddWebResourceRequestedFilter("*", Context.All, CoreWebView2WebResourceRequestSourceKinds.All);
        page.WebResourceRequested += (s, e) => {
            if (!CanFetch(e.Request.Uri, e.ResourceContext))
                e.Response = env.CreateWebResourceResponse(null, 403, "Forbidden", "Cache-Control: no-store");
        };
        page.PermissionRequested += PermissionRequested;
        page.WebMessageReceived += (s, e) => {
            if (e.Source != entry || page.Source != entry || stopping) return;
            string raw = e.WebMessageAsJson;
            if (raw.Length > MaxPacket || !raw.StartsWith("{")) return;
            try { Emit(new { type = "message", data = json.Deserialize<Packet>(raw) }); }
            catch { Fail("renderer"); }
        };
    }

    bool CanFetch(string url, Context kind)
    {
        if (url.StartsWith(origin + "/", StringComparison.Ordinal)) return true;
        if (url.StartsWith("blob:" + origin + "/", StringComparison.Ordinal) ||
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
        if (!armed || check || stopping || page.Source != entry || prompts.Count >= 2 ||
            (request.Uri != entry && request.Uri.TrimEnd('/') != origin)) return;
        string device;
        switch (request.PermissionKind) {
            case CoreWebView2PermissionKind.Microphone: device = "microphone"; break;
            case CoreWebView2PermissionKind.Camera: device = "camera"; break;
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
            if (allow && armed && !check && !stopping && page.Source == entry)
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
