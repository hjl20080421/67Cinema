using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

public sealed class MpvGestures : IDisposable
{
    private static readonly Regex Message = new Regex("\"event\"\\s*:\\s*\"client-message\"");
    private static readonly Regex Gesture = new Regex("\"args\"\\s*:\\s*\\[\\s*\"67-video-gesture\"\\s*,\\s*\"(single|double)\"\\s*\\]");
    private readonly NamedPipeClientStream pipe;
    private readonly ConcurrentQueue<string> gestures = new ConcurrentQueue<string>();

    public MpvGestures(string pipeName)
    {
        pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
        Task.Run((Action)Listen);
    }

    public string ReadNext()
    {
        string gesture;
        return gestures.TryDequeue(out gesture) ? gesture : null;
    }

    private void Listen()
    {
        try
        {
            pipe.Connect(6000);
            using (var reader = new StreamReader(pipe, new UTF8Encoding(false)))
            {
                string line;
                while ((line = reader.ReadLine()) != null)
                {
                    if (!Message.IsMatch(line)) continue;
                    var match = Gesture.Match(line);
                    if (match.Success) gestures.Enqueue(match.Groups[1].Value);
                }
            }
        }
        catch (IOException) { }
        catch (TimeoutException) { }
        catch (ObjectDisposedException) { }
    }

    public void Dispose()
    {
        pipe.Dispose();
    }
}

public static class MpvStatus
{
    private static readonly string[] Properties = { "time-pos", "pause", "eof-reached", "duration", "seeking", "paused-for-cache" };

    public static Task<string[]> ReadAsync(string pipeName, bool needsDuration)
    {
        return Task.Run(() => Read(pipeName, needsDuration));
    }

    public static CancellationTokenSource Watch(string pipeName, int processId)
    {
        var lifetime = new CancellationTokenSource();
        var process = Process.GetProcessById(processId);
        Task.Run(async () =>
        {
            using (process)
            {
                int missed = 0;
                try
                {
                    await Task.Delay(4000, lifetime.Token);
                    while (!lifetime.IsCancellationRequested && !process.HasExited)
                    {
                        if (Read(pipeName, false).Length > 0)
                            missed = 0;
                        else if (++missed >= 6 && !lifetime.IsCancellationRequested && !process.HasExited)
                        {
                            // 原生子窗口卡住时可能连 WPF 的激活消息也一起阻塞。
                            process.Kill();
                            break;
                        }
                        await Task.Delay(1000, lifetime.Token);
                    }
                }
                catch (OperationCanceledException) { }
                catch (InvalidOperationException) { }
                catch (System.ComponentModel.Win32Exception) { }
            }
        });
        return lifetime;
    }

    private static string[] Read(string pipeName, bool needsDuration)
    {
        int count = needsDuration ? Properties.Length : Properties.Length - 1;
        var replies = new List<string>(count);
        var encoding = new UTF8Encoding(false);
        try
        {
            using (var pipe = new NamedPipeClientStream(".", pipeName, PipeDirection.InOut, PipeOptions.Asynchronous))
            {
                pipe.Connect(150);
                using (var writer = new StreamWriter(pipe, encoding, 1024, true))
                using (var reader = new StreamReader(pipe, encoding, false, 1024, true))
                {
                    for (int i = 0; i < Properties.Length; i++)
                    {
                        if (!needsDuration && Properties[i] == "duration") continue;
                        writer.WriteLine("{\"command\":[\"get_property\",\"" + Properties[i] + "\"],\"request_id\":" + (i + 1) + "}");
                    }
                    writer.Flush();

                    var time = Stopwatch.StartNew();
                    while (replies.Count < count && time.ElapsedMilliseconds < 240)
                    {
                        var line = reader.ReadLineAsync();
                        if (!line.Wait(Math.Max(1, 240 - (int)time.ElapsedMilliseconds)) || line.Result == null)
                            break;
                        if (line.Result.IndexOf("\"request_id\"", StringComparison.Ordinal) >= 0)
                            replies.Add(line.Result);
                    }
                }
            }
        }
        catch (IOException) { }
        catch (TimeoutException) { }
        catch (AggregateException) { }
        return replies.ToArray();
    }
}
