using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using System.Windows.Forms;
using System.Web.Script.Serialization;

// Runs without a window, before Liuli activates its panel.
internal static class SelectionCapture
{
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint threadId, ref GUITHREADINFO info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr window, StringBuilder buffer, int maxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr window, StringBuilder buffer, int maxCount);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint count, INPUT[] input, int size);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int left, top, right, bottom; }
    [StructLayout(LayoutKind.Sequential)] struct GUITHREADINFO {
        public int cbSize, flags;
        public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
        public RECT rcCaret;
    }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public INPUTUNION data; }
    [StructLayout(LayoutKind.Explicit)] struct INPUTUNION {
        [FieldOffset(0)] public KEYBDINPUT keyboard;
        [FieldOffset(0)] public MOUSEINPUT mouse;
    }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT {
        public ushort key, scan; public uint flags, time; public UIntPtr extra;
    }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT {
        public int x, y; public uint data, flags, time; public UIntPtr extra;
    }
    static INPUT Key(ushort key, bool up) {
        return new INPUT { type = 1, data = new INPUTUNION {
            keyboard = new KEYBDINPUT { key = key, flags = up ? 2u : 0u }
        }};
    }

    static readonly string[] Terminals = new[] {
        "windowsterminal", "openconsole", "conhost", "cmd", "powershell", "pwsh", "mintty", "wezterm-gui", "alacritty"
    };
    static readonly string[] PrivacyApps = new[] {
        "1password", "bitwarden", "keepass", "keepassxc", "lastpass", "dashlane"
    };

    [STAThread]
    static void Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        try {
            if (args.Length >= 4 && args[0] == "--restore") {
                var target = new IntPtr(Int64.Parse(args[1]));
                uint expected = UInt32.Parse(args[2]), actual;
                var sender = new IntPtr(Int64.Parse(args[3]));
                bool wantPaste = args.Length >= 5 && args[4] == "--paste";
                WaitForModifiers();
                var current = GetForegroundWindow();
                uint targetThread = GetWindowThreadProcessId(target, out actual);
                bool restored = IsWindow(target) && actual == expected && (current == sender || current == target);
                if (restored && IsIconic(target)) ShowWindow(target, 9);
                if (restored) {
                    restored = IsWindowVisible(target) && (current == target || SetForegroundWindow(target));
                    Thread.Sleep(40);
                    restored = restored && GetForegroundWindow() == target;
                }
                bool pasted = false;
                string pasteFallbackReason = null;
                if (restored && wantPaste) {
                    string procName = GetProcessLowerName(actual);
                    if (Array.IndexOf(Terminals, procName) >= 0 || Array.IndexOf(PrivacyApps, procName) >= 0) {
                        pasteFallbackReason = "terminal_or_privacy";
                    } else if (IsWin32PasswordControl(targetThread) || IsFocusedPasswordElement()) {
                        pasteFallbackReason = "password";
                    } else {
                        var keys = new[] { Key(0x11, false), Key(0x56, false), Key(0x56, true), Key(0x11, true) };
                        pasted = SendInput(4, keys, Marshal.SizeOf(typeof(INPUT))) == 4;
                    }
                }
                Console.Write(new JavaScriptSerializer().Serialize(new { restored, pasted, pasteFallbackReason }));
                return;
            }

            bool contextOnly = args.Length >= 1 && args[0] == "--context-only";
            bool copyOnly = args.Length >= 1 && args[0] == "--copy-only";

            IntPtr explicitTarget = IntPtr.Zero;
            uint excludedPid = 0;
            if (contextOnly && args.Length >= 2) {
                long parsedHwnd;
                if (Int64.TryParse(args[1], out parsedHwnd) && parsedHwnd != 0)
                    explicitTarget = new IntPtr(parsedHwnd);
            }
            if (contextOnly && args.Length >= 3) {
                UInt32.TryParse(args[2], out excludedPid);
            }

            var foreground = explicitTarget != IntPtr.Zero ? explicitTarget : GetForegroundWindow();
            if (foreground == IntPtr.Zero || !IsWindow(foreground)) {
                if (contextOnly) {
                    Console.Write(new JavaScriptSerializer().Serialize(new { reading = (object)null }));
                    return;
                }
                throw new InvalidOperationException("未读取到选中文字，请先选中文字再按划词快捷键。");
            }

            uint owner;
            uint foregroundThread = GetWindowThreadProcessId(foreground, out owner);
            string processName = GetProcessLowerName(owner);
            bool isSelfApp = (excludedPid != 0 && owner == excludedPid) || processName == "liuli";
            bool isPrivacyApp = Array.IndexOf(PrivacyApps, processName) >= 0;

            if (!contextOnly && IsWin32PasswordControl(foregroundThread))
                throw new InvalidOperationException("不能读取密码输入框。");

            string appDisplay = (isPrivacyApp || isSelfApp) ? "" : GetAppDisplayName(owner, processName);
            string winTitle = (isPrivacyApp || isSelfApp) ? "" : ReadWindowTitle(foreground);
            if (winTitle == "琉璃 Liuli" || winTitle.StartsWith("琉璃 · ", StringComparison.Ordinal))
                isSelfApp = true;

            if (contextOnly) {
                if (isSelfApp || isPrivacyApp || (explicitTarget == IntPtr.Zero && (IsWin32PasswordControl(foregroundThread) || IsFocusedPasswordElement())) || IsWin32PasswordControl(foregroundThread)) {
                    Console.Write(new JavaScriptSerializer().Serialize(new { reading = (object)null }));
                } else {
                    Console.Write(new JavaScriptSerializer().Serialize(new {
                        reading = BuildReading(appDisplay, winTitle, "", "")
                    }));
                }
                return;
            }

            string selected = null;
            string nearby = "";
            string docUrl = "";
            bool password = false;
            // A broken accessibility provider must not hold the shortcut indefinitely.
            var reader = new Thread(() => {
                try {
                    var element = AutomationElement.FocusedElement;
                    if (element == null) return;
                    password = element.Current.IsPassword;
                    if (password) return;
                    var cur = element;
                    for (int i = 0; cur != null && i < 5; i++) {
                        object pattern;
                        if (cur.TryGetCurrentPattern(TextPattern.Pattern, out pattern)) {
                            var tp = (TextPattern)pattern;
                            var ranges = tp.GetSelection();
                            var text = new StringBuilder();
                            TextPatternRange firstRange = null;
                            foreach (var range in ranges) {
                                if (firstRange == null) firstRange = range;
                                text.Append(range.GetText(100000));
                            }
                            if (!String.IsNullOrWhiteSpace(text.ToString())) {
                                selected = text.ToString();
                                if (!isPrivacyApp && firstRange != null) {
                                    try {
                                        var expanded = firstRange.Clone();
                                        expanded.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -320);
                                        expanded.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, 320);
                                        nearby = Clip(expanded.GetText(900), 800);
                                    } catch { }
                                }
                                break;
                            }
                        }
                        if (!isPrivacyApp && String.IsNullOrEmpty(docUrl)) {
                            object vp;
                            if (cur.TryGetCurrentPattern(ValuePattern.Pattern, out vp)) {
                                string val = ((ValuePattern)vp).Current.Value ?? "";
                                if (val.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
                                    val.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
                                    val.StartsWith("file://", StringComparison.OrdinalIgnoreCase)) {
                                    docUrl = val;
                                }
                            }
                        }
                        cur = TreeWalker.ControlViewWalker.GetParent(cur);
                    }
                } catch { }
            });
            reader.IsBackground = true;
            reader.SetApartmentState(ApartmentState.MTA);
            reader.Start();
            reader.Join(750);
            if (password) throw new InvalidOperationException("不能读取密码输入框。");
            if (GetForegroundWindow() != foreground)
                throw new InvalidOperationException("当前应用已切换，请重新选择文字后按快捷键。");

            var readingObj = isPrivacyApp ? null : BuildReading(appDisplay, winTitle, docUrl, nearby);

            if (!copyOnly && !String.IsNullOrWhiteSpace(selected)) {
                Write(selected, "accessibility", null, readingObj);
                return;
            }
            // Ctrl+C interrupts jobs in terminals; only use their accessibility selection.
            if (Array.IndexOf(Terminals, processName) >= 0)
                throw new InvalidOperationException("终端未提供选中文字，请复制后使用卡片中的粘贴文本。");
            selected = CopySelection(foreground);
            if (String.IsNullOrWhiteSpace(selected))
                throw new InvalidOperationException("未读取到选中文字，请先选中文字再按划词快捷键。");
            Write(selected, "copy", null, readingObj);
        } catch (Exception error) {
            Write(null, null, error.Message, null);
        }
    }

    static object BuildReading(string appName, string windowTitle, string url, string nearbyText)
    {
        if (String.IsNullOrWhiteSpace(appName) && String.IsNullOrWhiteSpace(windowTitle) &&
            String.IsNullOrWhiteSpace(url) && String.IsNullOrWhiteSpace(nearbyText))
            return null;
        return new {
            appName = appName ?? "",
            windowTitle = windowTitle ?? "",
            url = url ?? "",
            nearbyText = nearbyText ?? ""
        };
    }

    static string GetProcessLowerName(uint pid)
    {
        if (pid == 0) return "";
        try { return Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); }
        catch { return ""; }
    }

    static string GetAppDisplayName(uint pid, string fallback)
    {
        if (pid == 0) return fallback;
        try {
            var proc = Process.GetProcessById((int)pid);
            string desc = proc.MainModule != null && proc.MainModule.FileVersionInfo != null
                ? proc.MainModule.FileVersionInfo.FileDescription
                : null;
            return !String.IsNullOrWhiteSpace(desc) ? desc.Trim() : proc.ProcessName;
        } catch {
            return fallback;
        }
    }

    static string ReadWindowTitle(IntPtr hwnd)
    {
        var sb = new StringBuilder(256);
        int len = GetWindowText(hwnd, sb, sb.Capacity);
        return len > 0 ? sb.ToString().Trim() : "";
    }

    static string Clip(string raw, int max)
    {
        if (String.IsNullOrWhiteSpace(raw)) return "";
        string t = raw.Trim();
        return t.Length <= max ? t : t.Substring(0, max) + "…";
    }

    static string CopySelection(IntPtr foreground)
    {
        // Release shortcut modifiers before synthesizing Ctrl+C.
        WaitForModifiers();
        var timer = Stopwatch.StartNew();
        if (GetForegroundWindow() != foreground)
            throw new InvalidOperationException("当前应用已切换，请重试。");

        // Materialize every native format before copying; keeping IDataObject alone
        // can refer to the new clipboard contents after the source owner changes.
        var backup = new DataObject();
        var original = ClipboardRead(() => Clipboard.GetDataObject());
        if (original != null) {
            foreach (string format in ClipboardRead(() => original.GetFormats(false))) {
                // OLE bookkeeping contains process-local handles, not user data.
                if (format == "DataObject" || format == "Ole Private Data") continue;
                try {
                    object value = ClipboardRead(() => original.GetData(format, false));
                    var stream = value as Stream;
                    if (stream != null) {
                        var copy = new MemoryStream();
                        long position = stream.CanSeek ? stream.Position : 0;
                        if (stream.CanSeek) stream.Position = 0;
                        stream.CopyTo(copy);
                        if (stream.CanSeek) stream.Position = position;
                        copy.Position = 0;
                        value = copy;
                    } else if (value is System.Drawing.Image) {
                        value = ((System.Drawing.Image)value).Clone();
                    }
                    if (value != null) backup.SetData(format, false, value);
                } catch { continue; }
            }
        }
        uint before = GetClipboardSequenceNumber(), copied = before;
        try {
            if (GetForegroundWindow() != foreground)
                throw new InvalidOperationException("当前应用已切换，请重试。");
            var keys = new[] { Key(0x11, false), Key(0x43, false), Key(0x43, true), Key(0x11, true) };
            if (SendInput(4, keys, Marshal.SizeOf(typeof(INPUT))) != 4)
                throw new InvalidOperationException("当前应用无法复制选中文字，请使用卡片中的粘贴文本。");
            timer.Restart();
            while (timer.ElapsedMilliseconds < 650) {
                Thread.Sleep(20);
                if (GetForegroundWindow() != foreground)
                    throw new InvalidOperationException("当前应用已切换，请重试。");
                copied = GetClipboardSequenceNumber();
                try {
                    if (copied != before && Clipboard.ContainsText(TextDataFormat.UnicodeText)) {
                        string text = Clipboard.GetText(TextDataFormat.UnicodeText);
                        copied = GetClipboardSequenceNumber();
                        return text;
                    }
                } catch (ExternalException) { }
            }
            return null; // Never use pre-existing clipboard text as a selection.
        } finally {
            // Preserve any newer copy made by the user or another application.
            if (copied != before && GetClipboardSequenceNumber() == copied) {
                try {
                    if (backup.GetFormats(false).Length == 0) Clipboard.Clear();
                    else Clipboard.SetDataObject(backup, true, 10, 50);
                } catch { }
            }
        }
    }

    static bool IsWin32PasswordControl(uint threadId)
    {
        if (threadId == 0) return false;
        var info = new GUITHREADINFO();
        info.cbSize = Marshal.SizeOf(typeof(GUITHREADINFO));
        if (!GetGUIThreadInfo(threadId, ref info) || info.hwndFocus == IntPtr.Zero)
            return false;
        var className = new StringBuilder(64);
        if (GetClassName(info.hwndFocus, className, className.Capacity) <= 0)
            return false;
        string name = className.ToString();
        bool isEdit = name.Equals("Edit", StringComparison.OrdinalIgnoreCase)
            || name.StartsWith("RichEdit", StringComparison.OrdinalIgnoreCase);
        if (!isEdit) return false;
        return (GetWindowLong(info.hwndFocus, -16) & 0x0020) != 0;
    }

    static bool IsFocusedPasswordElement()
    {
        bool isPwd = false;
        var probe = new Thread(() => {
            try {
                var el = AutomationElement.FocusedElement;
                if (el != null && el.Current.IsPassword) isPwd = true;
            } catch { }
        });
        probe.IsBackground = true;
        probe.SetApartmentState(ApartmentState.MTA);
        probe.Start();
        probe.Join(160);
        return isPwd;
    }

    static void WaitForModifiers()
    {
        var timer = Stopwatch.StartNew();
        while ((GetAsyncKeyState(0x12) & 0x8000) != 0 ||
               (GetAsyncKeyState(0x11) & 0x8000) != 0 ||
               (GetAsyncKeyState(0x10) & 0x8000) != 0 ||
               (GetAsyncKeyState(0x5B) & 0x8000) != 0 ||
               (GetAsyncKeyState(0x5C) & 0x8000) != 0) {
            if (timer.ElapsedMilliseconds > 1800)
                throw new InvalidOperationException("请松开快捷键后重试。");
            Thread.Sleep(15);
        }
    }
    static T ClipboardRead<T>(Func<T> read) {
        for (int attempt = 0; ; attempt++) {
            try { return read(); }
            catch (ExternalException) { if (attempt >= 8) throw; Thread.Sleep(25); }
        }
    }
    static void Write(string text, string method, string error, object reading) {
        Console.Write(new JavaScriptSerializer().Serialize(new { text, method, error, reading }));
    }
}
