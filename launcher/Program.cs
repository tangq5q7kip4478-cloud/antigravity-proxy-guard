using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;
using System.Runtime.InteropServices;

[assembly: System.Reflection.AssemblyTitle("Antigravity (Proxy)")]
[assembly: System.Reflection.AssemblyProduct("ProxyGate")]
[assembly: System.Reflection.AssemblyDescription("启动 Antigravity 前先过 ProxyGate 闸门，并把窗口绑定到本启动器的任务栏身份，使固定项与运行窗口合并成一个图标。")]
[assembly: System.Reflection.AssemblyCompany("ProxyGate")]
[assembly: System.Reflection.AssemblyVersion("1.1.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.1.0.0")]

[StructLayout(LayoutKind.Sequential)]
struct PROPERTYKEY { public Guid fmtid; public uint pid; }

[StructLayout(LayoutKind.Explicit, Size = 24)]
struct PROPVARIANT
{
    [FieldOffset(0)] public ushort vt;
    [FieldOffset(8)] public IntPtr pwszVal;
}

[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStore
{
    [PreserveSig] int GetCount(out uint c);
    [PreserveSig] int GetAt(uint i, out PROPERTYKEY k);
    [PreserveSig] int GetValue(ref PROPERTYKEY k, out PROPVARIANT v);
    [PreserveSig] int SetValue(ref PROPERTYKEY k, ref PROPVARIANT v);
    [PreserveSig] int Commit();
}

static class Program
{
    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropertyStore store);

    static string Dir;
    static string LogPath;

    static void Log(string msg)
    {
        try
        {
            File.AppendAllText(LogPath,
                DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + "\r\n",
                new UTF8Encoding(true));
        }
        catch { }
    }

    static PROPERTYKEY AumidKey()
    {
        PROPERTYKEY k = new PROPERTYKEY();
        k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        k.pid = 5; // PKEY_AppUserModel_ID
        return k;
    }

    static string ReadWindowAumid(IPropertyStore st)
    {
        PROPERTYKEY k = AumidKey();
        PROPVARIANT pv;
        if (st.GetValue(ref k, out pv) != 0 || pv.vt != 31 || pv.pwszVal == IntPtr.Zero) return "(none)";
        return Marshal.PtrToStringUni(pv.pwszVal);
    }

    // 把窗口的 AppUserModelID 改成给定值；成功与否以读回结果为准。
    static bool ApplyWindow(IntPtr hwnd, string aumid)
    {
        Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
        IPropertyStore st;
        int hr = SHGetPropertyStoreForWindow(hwnd, ref iid, out st);
        if (hr != 0 || st == null)
        {
            Log("SHGetPropertyStoreForWindow hwnd=" + hwnd + " hr=0x" + hr.ToString("X8"));
            return false;
        }
        try
        {
            PROPERTYKEY k = AumidKey();
            PROPVARIANT pv = new PROPVARIANT();
            pv.vt = 31; // VT_LPWSTR
            pv.pwszVal = Marshal.StringToCoTaskMemUni(aumid);
            int sv;
            try { sv = st.SetValue(ref k, ref pv); }
            finally { Marshal.FreeCoTaskMem(pv.pwszVal); }
            int cm = st.Commit();
            string after = ReadWindowAumid(st);
            Log(string.Format("window-aumid hwnd={0} SetValue=0x{1:X8} Commit=0x{2:X8} readback={3}",
                              hwnd, sv, cm, after));
            return string.Equals(after, aumid, StringComparison.OrdinalIgnoreCase);
        }
        finally { Marshal.ReleaseComObject(st); }
    }

    // 只处理“闸门启动之后”出现的窗口，并给窗口重建留时间。
    static int BindWindows(string exePath, string aumid, int timeoutMs, DateTime launchedAfterUtc, bool quiet)
    {
        string name = Path.GetFileNameWithoutExtension(exePath);
        var seen = new System.Collections.Generic.HashSet<string>();
        Stopwatch sw = Stopwatch.StartNew();
        int applied = 0;
        long lastAppliedAt = -1;

        while (sw.ElapsedMilliseconds < timeoutMs)
        {
            try
            {
                foreach (Process p in Process.GetProcessesByName(name))
                {
                    DateTime st;
                    try { st = p.StartTime.ToUniversalTime(); } catch { continue; }
                    if (launchedAfterUtc != DateTime.MinValue && st < launchedAfterUtc) continue;

                    IntPtr h = p.MainWindowHandle;
                    if (h == IntPtr.Zero) continue;

                    string key = p.Id + ":" + h.ToInt64();
                    if (!seen.Add(key)) continue;

                    if (ApplyWindow(h, aumid)) { applied++; lastAppliedAt = sw.ElapsedMilliseconds; }
                }
            }
            catch { }

            // 已经绑上并且 20 秒没有新窗口，就收工，绝不在后台常驻。
            if (applied > 0 && lastAppliedAt >= 0 && sw.ElapsedMilliseconds - lastAppliedAt > 20000) break;

            Thread.Sleep(1000);
        }

        if (!quiet)
            Log(applied > 0
                ? ("aumid-bound " + applied + " 个窗口")
                : ("aumid-apply 未找到可见窗口（" + (timeoutMs / 1000) + " 秒内）"));
        return applied > 0 ? 0 : 1;
    }

    static string IniPath { get { return Path.Combine(Dir, "antigravity-proxy.ini"); } }
    static string Q(string s) { return "\"" + s + "\""; }

    [STAThread]
    static int Main(string[] args)
    {
        Dir = AppDomain.CurrentDomain.BaseDirectory;
        LogPath = Path.Combine(Dir, "aumid-log.txt");

        string gate  = Path.Combine(Dir, "ProxyGate.ps1");
        string exe   = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                    @"Programs\antigravity\Antigravity.exe");
        string port  = "7890";
        string app   = "antigravity";
        string extra = "";
        string aumid = "auto";
        bool allowTun = true;

        // ---- 读取与启动器同目录的 ini ----
        try
        {
            if (File.Exists(IniPath))
            {
                foreach (string raw in File.ReadAllLines(IniPath))
                {
                    string line = raw.Trim();
                    if (line.Length == 0 || line.StartsWith(";") || line.StartsWith("#")) continue;
                    int eq = line.IndexOf('=');
                    if (eq < 1) continue;
                    string k = line.Substring(0, eq).Trim().ToLowerInvariant();
                    string v = line.Substring(eq + 1).Trim().Trim('"');
                    switch (k)
                    {
                        case "gate":     gate = v; break;
                        case "app":      app = v; break;
                        case "port":     port = v; break;
                        case "exe":      exe = v; break;
                        case "extra":    extra = v; break;
                        case "aumid":    aumid = v; break;
                        case "allowtun": allowTun = (v != "0"); break;
                    }
                }
            }
        }
        catch (Exception e) { Log("ini 读取失败: " + e.Message); }

        // aumid=auto 用启动器自身的完整路径：Windows 给未打包应用的固定项身份就是目标 exe 路径，
        // 窗口带同一个字符串，任务栏才会把“固定的”和“正在运行的”合成一个按钮。
        if (string.IsNullOrEmpty(aumid) || aumid.Equals("auto", StringComparison.OrdinalIgnoreCase))
        {
            try { aumid = System.Reflection.Assembly.GetExecutingAssembly().Location; } catch { }
            if (string.IsNullOrEmpty(aumid)) aumid = Path.Combine(Dir, "Antigravity Proxy.exe");
        }
        Log("aumid-resolved  " + aumid);

        // 看门狗：无论监听线程遇到什么（被占用的窗口、卡住的 COM 调用），启动器都不许赖在后台。
        int wdMs = 125000;
        string wdEnv = Environment.GetEnvironmentVariable("PROXYGATE_WATCHDOG_MS");
        int wdParsed;
        if (!string.IsNullOrEmpty(wdEnv) && int.TryParse(wdEnv, out wdParsed) && wdParsed >= 2000) wdMs = wdParsed;
        Log("watchdog armed " + wdMs + "ms  pid=" + Process.GetCurrentProcess().Id);
        Thread wd = new Thread(delegate()
        {
            try { Thread.Sleep(wdMs); } catch { }
            Log("watchdog fired -> exit");
            Environment.Exit(0);
        });
        wd.IsBackground = true;
        wd.Start();

        bool check = false, applyOnly = false;
        foreach (string a in args)
        {
            if (a.Equals("--check", StringComparison.OrdinalIgnoreCase)) check = true;
            if (a.Equals("--apply-aumid", StringComparison.OrdinalIgnoreCase)) applyOnly = true;
        }

        if (applyOnly)
        {
            Log("mode=apply-aumid target=" + exe);
            return BindWindows(exe, aumid, 15000, DateTime.MinValue, false);
        }

        if (!File.Exists(exe))
        {
            System.Windows.Forms.MessageBox.Show(
                "找不到 Antigravity.exe：\n" + exe + "\n\n请编辑 " + IniPath + " 里的 exe= 这一行。",
                "ProxyGate", System.Windows.Forms.MessageBoxButtons.OK,
                System.Windows.Forms.MessageBoxIcon.Error);
            Log("DENY: exe not found " + exe);
            return 2;
        }
        if (!File.Exists(gate))
        {
            System.Windows.Forms.MessageBox.Show(
                "找不到 ProxyGate.ps1：\n" + gate + "\n\n安装不完整，请重新运行 install.ps1。",
                "ProxyGate", System.Windows.Forms.MessageBoxButtons.OK,
                System.Windows.Forms.MessageBoxIcon.Error);
            Log("DENY: gate not found " + gate);
            return 4;
        }

        string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),
                                 @"WindowsPowerShell\v1.0\powershell.exe");

        StringBuilder sb = new StringBuilder();
        sb.Append("-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ").Append(Q(gate));
        sb.Append(" -App ").Append(app);
        sb.Append(" -ProxyPort ").Append(port);
        if (allowTun) sb.Append(" -AllowTun");
        sb.Append(" -ExePath ").Append(Q(exe));
        if (extra.Length > 0) sb.Append(" -ExtraArgs ").Append(Q(extra));
        if (check) sb.Append(" -CheckOnly");

        ProcessStartInfo psi = new ProcessStartInfo(ps, sb.ToString());
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WindowStyle = ProcessWindowStyle.Hidden;

        if (check)
        {
            // 自检：把闸门的输出落到 check-last.txt，退出码原样返回。
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            using (Process p = Process.Start(psi))
            {
                string stdout = p.StandardOutput.ReadToEnd();
                string stderr = p.StandardError.ReadToEnd();
                p.WaitForExit();
                try
                {
                    File.WriteAllText(Path.Combine(Dir, "check-last.txt"),
                        stdout + (stderr.Length > 0 ? "\r\nexit=" + p.ExitCode + "\r\n" + stderr
                                                    : "\r\nexit=" + p.ExitCode),
                        new UTF8Encoding(true));
                }
                catch { }
                return p.ExitCode;
            }
        }

        DateTime launchedAfter = DateTime.UtcNow.AddSeconds(-5);
        try { Process.Start(psi); }
        catch (Exception e)
        {
            System.Windows.Forms.MessageBox.Show("无法启动闸门：\n" + e.Message,
                "ProxyGate", System.Windows.Forms.MessageBoxButtons.OK,
                System.Windows.Forms.MessageBoxIcon.Error);
            Log("LAUNCH-FAIL " + e.Message);
            return 3;
        }
        Log("gate started (hidden)");

        // 闸门通过后 Antigravity 才会出现；把它的窗口绑到启动器的任务栏身份。
        BindWindows(exe, aumid, 120000, launchedAfter, false);
        return 0;
    }
}