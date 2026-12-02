using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

public sealed class PlayerMouseSequence
{
    private struct Click
    {
        public int X, Y;
        public long Time;
        public bool IsDouble;
    }

    private readonly long interval;
    private readonly int toleranceX;
    private readonly int toleranceY;
    private readonly Queue<string> gestures = new Queue<string>();
    private Click? down;
    private Click? first;

    public PlayerMouseSequence(int milliseconds, int toleranceX, int toleranceY)
    {
        interval = Stopwatch.Frequency * (long)milliseconds / 1000;
        this.toleranceX = toleranceX;
        this.toleranceY = toleranceY;
    }

    private bool Nearby(Click click, int x, int y)
    {
        return Math.Abs(click.X - x) <= toleranceX && Math.Abs(click.Y - y) <= toleranceY;
    }

    public void Press(int x, int y, long time)
    {
        bool isDouble = first.HasValue && time - first.Value.Time <= interval && Nearby(first.Value, x, y);
        if (first.HasValue && !isDouble) gestures.Enqueue("single");
        first = null;
        down = new Click { X = x, Y = y, Time = time, IsDouble = isDouble };
    }

    public void Release(int x, int y, bool inside, long time)
    {
        if (!down.HasValue) return;
        Click click = down.Value;
        down = null;
        if (!inside || !Nearby(click, x, y))
        {
            if (click.IsDouble) gestures.Enqueue("single");
            return;
        }

        if (click.IsDouble) gestures.Enqueue("double");
        else if (time - click.Time >= interval) gestures.Enqueue("single");
        else first = click;
    }

    public string ReadNext(long now)
    {
        if (first.HasValue && now - first.Value.Time > interval)
        {
            first = null;
            gestures.Enqueue("single");
        }
        return gestures.Count > 0 ? gestures.Dequeue() : null;
    }
}

public sealed class PlayerSurfaceMouse : IDisposable
{
    private const int MouseHook = 14;
    private const int LeftDown = 0x0201;
    private const int LeftUp = 0x0202;
    private const uint Quit = 0x0012;

    private readonly IntPtr panel;
    private readonly IntPtr owner;
    private readonly PlayerMouseSequence sequence;
    private readonly object sync = new object();
    private readonly TaskCompletionSource<bool> ready = new TaskCompletionSource<bool>();
    private readonly HookProcedure callback;
    private volatile bool disposed;
    private volatile uint threadId;
    private bool ownsPress;

    private PlayerSurfaceMouse(IntPtr panel, IntPtr owner, int milliseconds, int toleranceX, int toleranceY)
    {
        this.panel = panel;
        this.owner = owner;
        sequence = new PlayerMouseSequence(milliseconds, toleranceX, toleranceY);
        callback = HandleMouse;
    }

    public static PlayerSurfaceMouse TryStart(IntPtr panel, IntPtr owner, int milliseconds, int toleranceX, int toleranceY)
    {
        var listener = new PlayerSurfaceMouse(panel, owner, milliseconds, toleranceX, toleranceY);
        var thread = new Thread(listener.Listen) { IsBackground = true, Name = "67 Cinema video mouse" };
        thread.Start();
        if (listener.ready.Task.Wait(500) && listener.ready.Task.Result) return listener;
        listener.Dispose();
        return null;
    }

    private void Listen()
    {
        IntPtr hook = IntPtr.Zero;
        try
        {
            // Hook points use physical desktop coordinates, including on mixed-DPI monitors.
            try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (EntryPointNotFoundException) { }
            Message message;
            PeekMessage(out message, IntPtr.Zero, 0, 0, 0);
            threadId = GetCurrentThreadId();
            if (!disposed) hook = SetWindowsHookEx(MouseHook, callback, GetModuleHandle(null), 0);
            ready.TrySetResult(hook != IntPtr.Zero);
            if (hook == IntPtr.Zero || disposed) return;
            while (GetMessage(out message, IntPtr.Zero, 0, 0) > 0) { }
        }
        finally
        {
            ready.TrySetResult(false);
            if (hook != IntPtr.Zero) UnhookWindowsHookEx(hook);
        }
    }

    private bool IsVideoHit(Point point)
    {
        Rect rect;
        if (!IsWindowVisible(panel) || !GetWindowRect(panel, out rect) ||
            point.X < rect.Left || point.X >= rect.Right || point.Y < rect.Top || point.Y >= rect.Bottom)
            return false;

        IntPtr hit = WindowFromPoint(point);
        // WindowsFormsHost can report its parent over the same video rectangle.
        return hit == panel || hit == owner || IsChild(panel, hit) ||
            (IsChild(owner, hit) && IsChild(hit, panel));
    }

    private IntPtr HandleMouse(int code, IntPtr message, IntPtr data)
    {
        if (disposed || code != 0) return CallNextHookEx(IntPtr.Zero, code, message, data);
        int kind = message.ToInt32();
        // Only keep left-button events on the video surface. All mouse input continues to Windows.
        if (kind == LeftDown || (kind == LeftUp && ownsPress))
        {
            Point point = (Point)Marshal.PtrToStructure(data, typeof(Point));
            TrackButton(kind, point);
        }
        return CallNextHookEx(IntPtr.Zero, code, message, data);
    }

    private void TrackButton(int kind, Point point)
    {
        bool inside = IsVideoHit(point);
        long time = Stopwatch.GetTimestamp();
        if (kind == LeftDown)
        {
            ownsPress = inside;
            if (inside) lock (sync) sequence.Press(point.X, point.Y, time);
        }
        else if (ownsPress)
        {
            ownsPress = false;
            lock (sync) sequence.Release(point.X, point.Y, inside, time);
        }
    }

    public string ReadNext()
    {
        lock (sync) return sequence.ReadNext(Stopwatch.GetTimestamp());
    }

    public void Dispose()
    {
        disposed = true;
        uint id = threadId;
        if (id != 0) PostThreadMessage(id, Quit, UIntPtr.Zero, IntPtr.Zero);
    }

    private delegate IntPtr HookProcedure(int code, IntPtr message, IntPtr data);

    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Message
    {
        public IntPtr Window;
        public uint Id;
        public UIntPtr WParam;
        public IntPtr LParam;
        public uint Time;
        public Point Point;
        public uint Reserved;
    }

    [DllImport("user32.dll", EntryPoint = "SetWindowsHookExW", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int id, HookProcedure procedure, IntPtr module, uint thread);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
    [DllImport("user32.dll", EntryPoint = "GetMessageW")]
    private static extern int GetMessage(out Message message, IntPtr window, uint min, uint max);
    [DllImport("user32.dll", EntryPoint = "PeekMessageW")]
    private static extern bool PeekMessage(out Message message, IntPtr window, uint min, uint max, uint remove);
    [DllImport("user32.dll", EntryPoint = "PostThreadMessageW")]
    private static extern bool PostThreadMessage(uint thread, uint message, UIntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern bool IsChild(IntPtr parent, IntPtr window);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", EntryPoint = "GetModuleHandleW")]
    private static extern IntPtr GetModuleHandle([MarshalAs(UnmanagedType.LPWStr)] string module);
}
