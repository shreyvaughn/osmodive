using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace OsmoDive.App;

/// <summary>The Win32 calls OsmoDive needs, written by hand. Coordinates are physical pixels (the app is PerMonitorV2).</summary>
internal static class Native
{
    // ---- Input -------------------------------------------------------------------------------------------------

    public const int INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    public const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_KEYUP = 0x2, KEYEVENTF_UNICODE = 0x4, KEYEVENTF_SCANCODE = 0x8;
    public const uint MOUSEEVENTF_MOVE = 0x1, MOUSEEVENTF_LEFTDOWN = 0x2, MOUSEEVENTF_LEFTUP = 0x4, MOUSEEVENTF_RIGHTDOWN = 0x8, MOUSEEVENTF_RIGHTUP = 0x10,
        MOUSEEVENTF_WHEEL = 0x800, MOUSEEVENTF_VIRTUALDESK = 0x4000, MOUSEEVENTF_ABSOLUTE = 0x8000;

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT { public int dx, dy; public int mouseData; public uint dwFlags, time; public nint dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public nint dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    public struct HARDWAREINPUT { public uint uMsg; public ushort wParamL, wParamH; }

    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT { public int type; public InputUnion u; }

    [DllImport("user32.dll", SetLastError = true)] public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
    [DllImport("user32.dll")] public static extern short VkKeyScanW(char ch);
    [DllImport("user32.dll")] public static extern uint MapVirtualKeyW(uint uCode, uint uMapType);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    /// <summary>High bit set: the key is down now. Reflects real and injected keys.</summary>
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);

    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    /// <summary>dwTime is the tick count (GetTickCount, milliseconds) of the last input in this session.</summary>
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    public const int SM_XVIRTUALSCREEN = 76, SM_YVIRTUALSCREEN = 77, SM_CXVIRTUALSCREEN = 78, SM_CYVIRTUALSCREEN = 79;

    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    // ---- Windows -----------------------------------------------------------------------------------------------

    [DllImport("user32.dll")] public static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] public static extern nint GetShellWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool AllowSetForegroundWindow(uint pid);
    public const uint ASFW_ANY = 0xFFFFFFFF;
    [DllImport("user32.dll")] public static extern bool IsHungAppWindow(nint hwnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(nint hwnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(nint hwnd, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(nint hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindow(nint hwnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(nint hwnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(nint hwnd, out int pid);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(nint hwnd, out RECT rect);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(nint hwnd, StringBuilder text, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(nint hwnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern nint WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern nint GetAncestor(nint hwnd, uint flags);
    public const uint GA_ROOT = 2;
    [DllImport("user32.dll")] public static extern nint GetWindow(nint hwnd, uint cmd);
    public const uint GW_OWNER = 4;

    public delegate bool EnumProc(nint hwnd, nint lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc proc, nint lParam);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(nint parent, EnumProc proc, nint lParam);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] public static extern nint GetWindowLongPtr(nint hwnd, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] public static extern nint SetWindowLongPtr(nint hwnd, int index, nint value);
    public const int GWL_EXSTYLE = -20, GWL_STYLE = -16;
    public const long WS_POPUP = 0x80000000;
    public const long WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80, WS_EX_LAYERED = 0x80000, WS_EX_NOACTIVATE = 0x8000000, WS_EX_TOPMOST = 0x8;

    [DllImport("user32.dll")] public static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);
    public static readonly nint HWND_TOPMOST = -1;
    public const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40;
    public const int SW_RESTORE = 9;

    [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(nint hwnd, uint affinity);

    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(nint hwnd, int attribute, out int value, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD = 19, DWMWA_CLOAKED = 14;

    /// <summary>True when DWM hides the window: a suspended Store app, a window on another virtual desktop.</summary>
    public static bool Cloaked(nint hwnd) => DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out var c, sizeof(int)) == 0 && c != 0;

    /// <summary>A dark title bar. Windows 10 before 20H1 used attribute 19. A failure leaves the light one.</summary>
    public static void DarkTitle(nint hwnd)
    {
        var on = 1;
        if (DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, ref on, sizeof(int)) != 0)
            DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE_OLD, ref on, sizeof(int));
    }
    /// <summary>Windows 10 2004 and later: the window is left out of screenshots and screen recordings.</summary>
    public const uint WDA_EXCLUDEFROMCAPTURE = 0x11;

    [DllImport("user32.dll")] public static extern nint MonitorFromWindow(nint hwnd, uint flags);
    [DllImport("user32.dll")] public static extern nint MonitorFromPoint(POINT p, uint flags);
    public const uint MONITOR_DEFAULTTONEAREST = 2, MONITOR_DEFAULTTOPRIMARY = 1;
    [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
    [DllImport("user32.dll")] public static extern bool GetMonitorInfoW(nint monitor, ref MONITORINFO info);
    [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(nint monitor, int type, out uint dpiX, out uint dpiY);
    public const int MDT_EFFECTIVE_DPI = 0;
    public const int WM_DPICHANGED = 0x02E0;

    // ---- Hooks -------------------------------------------------------------------------------------------------

    public const int WH_KEYBOARD_LL = 13, WH_MOUSE_LL = 14;
    public const int WM_KEYDOWN = 0x100, WM_KEYUP = 0x101, WM_SYSKEYDOWN = 0x104, WM_SYSKEYUP = 0x105;
    public const int WM_LBUTTONDOWN = 0x201, WM_RBUTTONDOWN = 0x204, WM_MBUTTONDOWN = 0x207, WM_XBUTTONDOWN = 0x20B;
    public const uint LLKHF_INJECTED = 0x10, LLMHF_INJECTED = 0x1;

    [StructLayout(LayoutKind.Sequential)] public struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public nint dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct MSLLHOOKSTRUCT { public POINT pt; public uint mouseData, flags, time; public nint dwExtraInfo; }

    public delegate nint HookProc(int code, nint wParam, nint lParam);
    [DllImport("user32.dll", SetLastError = true)] public static extern nint SetWindowsHookExW(int id, HookProc proc, nint module, uint thread);
    [DllImport("user32.dll")] public static extern bool UnhookWindowsHookEx(nint hook);
    [DllImport("user32.dll")] public static extern nint CallNextHookEx(nint hook, int code, nint wParam, nint lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern nint GetModuleHandleW(string? name);

    public delegate void WinEventProc(nint hook, uint ev, nint hwnd, int idObject, int idChild, uint thread, uint time);
    [DllImport("user32.dll")] public static extern nint SetWinEventHook(uint min, uint max, nint module, WinEventProc proc, uint pid, uint thread, uint flags);
    [DllImport("user32.dll")] public static extern bool UnhookWinEvent(nint hook);
    public const uint EVENT_SYSTEM_FOREGROUND = 3, WINEVENT_OUTOFCONTEXT = 0;

    [StructLayout(LayoutKind.Sequential)] public struct MSG { public nint hwnd; public uint message; public nint wParam, lParam; public uint time; public POINT pt; }
    [DllImport("user32.dll")] public static extern int GetMessageW(out MSG msg, nint hwnd, uint min, uint max);
    [DllImport("user32.dll")] public static extern bool TranslateMessage(ref MSG msg);
    [DllImport("user32.dll")] public static extern nint DispatchMessageW(ref MSG msg);
    [DllImport("user32.dll")] public static extern bool PostThreadMessageW(uint thread, uint msg, nint wParam, nint lParam);
    [DllImport("user32.dll")] public static extern bool PeekMessageW(out MSG msg, nint hwnd, uint min, uint max, uint remove);
    public const uint WM_QUIT = 0x12, WM_TIMER = 0x113, PM_NOREMOVE = 0;
    /// <summary>With no window, the timer posts WM_TIMER to the calling thread's queue; the return value is the timer id.</summary>
    [DllImport("user32.dll")] public static extern nuint SetTimer(nint hwnd, nuint id, uint ms, nint proc);
    [DllImport("user32.dll")] public static extern bool KillTimer(nint hwnd, nuint id);

    // ---- Hotkey, session, power --------------------------------------------------------------------------------

    [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(nint hwnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(nint hwnd, int id);
    public const uint MOD_ALT = 0x1, MOD_CONTROL = 0x2, MOD_SHIFT = 0x4, MOD_WIN = 0x8, MOD_NOREPEAT = 0x4000;
    public const int WM_HOTKEY = 0x312, WM_WTSSESSION_CHANGE = 0x2B1, WM_POWERBROADCAST = 0x218;
    public const int WTS_CONSOLE_DISCONNECT = 0x2, WTS_REMOTE_DISCONNECT = 0x4, WTS_SESSION_LOCK = 0x7;
    public const int PBT_APMSUSPEND = 0x4;

    [DllImport("wtsapi32.dll")] public static extern bool WTSRegisterSessionNotification(nint hwnd, int flags);
    [DllImport("wtsapi32.dll")] public static extern bool WTSUnRegisterSessionNotification(nint hwnd);
    public const int NOTIFY_FOR_THIS_SESSION = 0;

    [DllImport("user32.dll", SetLastError = true)] public static extern bool DestroyIcon(nint icon);

    // ---- Processes ---------------------------------------------------------------------------------------------

    public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000, TOKEN_QUERY = 0x8;
    [DllImport("kernel32.dll", SetLastError = true)] public static extern nint OpenProcess(uint access, bool inherit, int pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(nint handle);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool QueryFullProcessImageNameW(nint process, int flags, StringBuilder path, ref int size);
    [DllImport("advapi32.dll", SetLastError = true)] public static extern bool OpenProcessToken(nint process, uint access, out nint token);
    [DllImport("advapi32.dll", SetLastError = true)] public static extern bool GetTokenInformation(nint token, int cls, out int info, int length, out int returned);
    public const int TokenElevation = 20;
    public const int ERROR_ACCESS_DENIED = 5;

    // ---- Shell -------------------------------------------------------------------------------------------------

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] public static extern int AssocQueryStringW(uint flags, uint str, string assoc, string? extra, StringBuilder? output, ref uint size);
    public const uint ASSOCSTR_EXECUTABLE = 2, ASSOCF_IS_PROTOCOL = 0x1000;

    // ---- Helpers -----------------------------------------------------------------------------------------------

    public static int Pid(nint hwnd) { GetWindowThreadProcessId(hwnd, out var pid); return pid; }

    public static string Title(nint hwnd)
    {
        var sb = new StringBuilder(512);
        GetWindowTextW(hwnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static string ClassName(nint hwnd)
    {
        var sb = new StringBuilder(256);
        GetClassNameW(hwnd, sb, sb.Capacity);
        return sb.ToString();
    }

    public static RECT Rect(nint hwnd) => GetWindowRect(hwnd, out var r) ? r : default;

    /// <summary>The full path of a process's program, or null when Windows will not say.</summary>
    public static string? ExePath(int pid)
    {
        var h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
        if (h == 0) return null;
        try
        {
            var sb = new StringBuilder(1024); var size = sb.Capacity;
            return QueryFullProcessImageNameW(h, 0, sb, ref size) ? sb.ToString() : null;
        }
        finally { CloseHandle(h); }
    }

    private static readonly int Self = Environment.ProcessId;
    private static bool? selfElevated;

    public static bool SelfElevated => selfElevated ??= Elevated(Self) == true;

    /// <summary>True when the process runs as administrator, null when Windows will not tell.</summary>
    private static bool? Elevated(int pid)
    {
        var h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
        if (h == 0) return Marshal.GetLastWin32Error() == ERROR_ACCESS_DENIED ? true : null;
        try
        {
            if (!OpenProcessToken(h, TOKEN_QUERY, out var token))
                return Marshal.GetLastWin32Error() == ERROR_ACCESS_DENIED ? true : null;
            try { return GetTokenInformation(token, TokenElevation, out var e, sizeof(int), out _) ? e != 0 : null; }
            finally { CloseHandle(token); }
        }
        finally { CloseHandle(h); }
    }

    /// <summary>
    /// Windows blocks input from a normal app into an app that runs as administrator (UIPI), and says nothing.
    /// So OsmoDive checks first. A process that refuses even to be asked counts as blocked.
    /// </summary>
    public static bool Blocked(int pid) => !SelfElevated && pid != Self && Elevated(pid) == true;

    /// <summary>
    /// Brings a window to the front. Windows only lets the app that had the last input do that. Tries in order: a plain
    /// SetForegroundWindow; Alt held around it (a blank key in between keeps menus shut); then joining the front thread's
    /// input for a moment, never with a hung window. Another app's window is raised from a worker thread, so a hung app
    /// can never freeze OsmoDive's UI; the wait is capped.
    /// </summary>
    public static bool Raise(nint hwnd)
    {
        if (hwnd == 0 || !IsWindow(hwnd)) return false;
        // OsmoDive's own windows: activation messages come to this thread, so it must not wait on a worker.
        if (Pid(hwnd) == Environment.ProcessId) return RaiseHere(hwnd);
        var work = Task.Run(() => RaiseHere(hwnd));
        try { return work.Wait(1500) && work.Result; }
        catch (Exception e) { Log("raise", e); return false; }
    }

    /// <summary>The same as <see cref="Raise"/> without blocking the caller.</summary>
    public static Task<bool> RaiseAsync(nint hwnd) =>
        hwnd != 0 && Pid(hwnd) == Environment.ProcessId ? Task.FromResult(RaiseHere(hwnd)) : Task.Run(() => RaiseHere(hwnd));

    private static bool RaiseHere(nint hwnd)
    {
        try
        {
            if (!IsWindow(hwnd)) return false;
            if (IsIconic(hwnd)) ShowWindow(hwnd, SW_RESTORE);
            if (GetForegroundWindow() == hwnd) return true;
            if (SetForegroundWindow(hwnd) && GetForegroundWindow() == hwnd) return true;
            // Alt down counts as this app's input, which unlocks the foreground. The blank key stops Alt from opening a menu.
            Input.AltDown();
            try { SetForegroundWindow(hwnd); }
            finally { Input.AltUpQuietly(); }
            if (GetForegroundWindow() == hwnd) return true;
            var front = GetForegroundWindow();
            if (front == 0 || IsHungAppWindow(front) || IsHungAppWindow(hwnd)) return false;
            // A thread needs a message queue before it can join another's input.
            PeekMessageW(out _, 0, 0, 0, PM_NOREMOVE);
            var frontThread = GetWindowThreadProcessId(front, out _);
            var me = GetCurrentThreadId();
            var joined = frontThread != 0 && frontThread != me && AttachThreadInput(me, frontThread, true);
            try
            {
                BringWindowToTop(hwnd);
                SetForegroundWindow(hwnd);
            }
            finally { if (joined) AttachThreadInput(me, frontThread, false); }
            return GetForegroundWindow() == hwnd;
        }
        catch (Exception e) { Log("raise", e); return false; }
    }

    /// <summary>The work area (screen minus taskbar) of the monitor that shows this window, or the primary one.</summary>
    public static RECT WorkArea(nint hwnd)
    {
        var mon = hwnd != 0 ? MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) : MonitorFromPoint(default, MONITOR_DEFAULTTOPRIMARY);
        var info = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
        return GetMonitorInfoW(mon, ref info) ? info.rcWork : new RECT { Right = 1280, Bottom = 800 };
    }

    /// <summary>The program that opens web addresses, such as msedge.exe.</summary>
    public static string? DefaultBrowser()
    {
        uint size = 1024;
        var sb = new StringBuilder((int)size);
        return AssocQueryStringW(ASSOCF_IS_PROTOCOL, ASSOCSTR_EXECUTABLE, "https", null, sb, ref size) == 0 ? sb.ToString() : null;
    }

    /// <summary>The first n characters, never half of one (Swift String.prefix).</summary>
    public static string Prefix(string s, int n)
    {
        var info = new System.Globalization.StringInfo(s);
        return info.LengthInTextElements <= n ? s : info.SubstringByTextElements(0, Math.Max(0, n));
    }

    /// <summary>Writes the failure to the app log (type, message, stack; never what the owner said).</summary>
    public static void Log(string what, Exception e) => AppLog.Error(what, e);
}
