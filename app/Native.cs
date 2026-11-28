// PC Hub - native helpers (compiled by Add-Type in Windows PowerShell 5.1).
// Keep this file C# 5 compatible (no $"", no ?., no => members) and ASCII only.
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;

namespace PCHub
{
    public class CleanResult
    {
        public long Bytes;
        public int Files;
        public int Failed;
    }

    public static class Native
    {
        // ------------------------------------------------------------------ CPU usage
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetSystemTimes(out long idleTime, out long kernelTime, out long userTime);

        private static long _lastIdle, _lastKernel, _lastUser;
        private static bool _hasLast;
        private static readonly object _cpuLock = new object();

        /// <summary>CPU usage in percent since the previous call (-1 on the first call).</summary>
        public static double CpuUsage()
        {
            lock (_cpuLock)
            {
                long idle, kernel, user;
                if (!GetSystemTimes(out idle, out kernel, out user)) return -1;
                double result = -1;
                if (_hasLast)
                {
                    long dIdle = idle - _lastIdle;
                    long dTotal = (kernel - _lastKernel) + (user - _lastUser); // kernel time includes idle
                    if (dTotal > 0) result = Math.Max(0, Math.Min(100, (dTotal - dIdle) * 100.0 / dTotal));
                }
                _lastIdle = idle; _lastKernel = kernel; _lastUser = user; _hasLast = true;
                return result;
            }
        }

        // ------------------------------------------------------------------ Memory
        [StructLayout(LayoutKind.Sequential)]
        private struct MEMORYSTATUSEX
        {
            public uint dwLength;
            public uint dwMemoryLoad;
            public ulong ullTotalPhys;
            public ulong ullAvailPhys;
            public ulong ullTotalPageFile;
            public ulong ullAvailPageFile;
            public ulong ullTotalVirtual;
            public ulong ullAvailVirtual;
            public ulong ullAvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GlobalMemoryStatusEx(ref MEMORYSTATUSEX buffer);

        /// <summary>[0] = total physical bytes, [1] = available physical bytes.</summary>
        public static ulong[] Memory()
        {
            MEMORYSTATUSEX m = new MEMORYSTATUSEX();
            m.dwLength = (uint)Marshal.SizeOf(typeof(MEMORYSTATUSEX));
            if (!GlobalMemoryStatusEx(ref m)) return new ulong[] { 0, 0 };
            return new ulong[] { m.ullTotalPhys, m.ullAvailPhys };
        }

        // ------------------------------------------------------------------ Mouse acceleration
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool SystemParametersInfo(uint uiAction, uint uiParam, int[] pvParam, uint fWinIni);

        /// <summary>SPI_SETMOUSE: applies immediately and persists (SPIF_UPDATEINIFILE | SPIF_SENDCHANGE).</summary>
        public static bool SetMouseAcceleration(int threshold1, int threshold2, int speed)
        {
            return SystemParametersInfo(0x0004, 0, new int[] { threshold1, threshold2, speed }, 0x01 | 0x02);
        }

        // ------------------------------------------------------------------ Window styling
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

        /// <summary>Dark title bar (Win10 20H1+/Win11) and caption color (Win11). colorRef = 0x00BBGGRR.</summary>
        public static void StyleWindow(IntPtr hwnd, int colorRef)
        {
            try
            {
                int on = 1;
                if (DwmSetWindowAttribute(hwnd, 20, ref on, 4) != 0) DwmSetWindowAttribute(hwnd, 19, ref on, 4);
                int c = colorRef;
                DwmSetWindowAttribute(hwnd, 35, ref c, 4);
            }
            catch { }
        }

        // ------------------------------------------------------------------ Recycle bin
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHEmptyRecycleBin(IntPtr hwnd, string pszRootPath, uint dwFlags);

        public static int EmptyRecycleBin()
        {
            // SHERB_NOCONFIRMATION | SHERB_NOPROGRESSUI | SHERB_NOSOUND
            return SHEmptyRecycleBin(IntPtr.Zero, null, 0x1 | 0x2 | 0x4);
        }

        // ------------------------------------------------------------------ Measure / clean folders
        // Safety rules:
        //  * never follows junctions or symbolic links (reparse points are skipped, not entered, not deleted)
        //  * the root folder itself is never deleted, only its contents
        //  * files in use are skipped (counted in Failed)
        //  * minAgeHours > 0 keeps anything created or modified more recently than that

        public static CleanResult Measure(string path, string pattern, double minAgeHours, bool recurse)
        {
            return Walk(path, pattern, minAgeHours, recurse, false);
        }

        public static CleanResult Clean(string path, string pattern, double minAgeHours, bool recurse)
        {
            return Walk(path, pattern, minAgeHours, recurse, true);
        }

        private static bool IsReparse(FileAttributes a)
        {
            return (a & FileAttributes.ReparsePoint) == FileAttributes.ReparsePoint;
        }

        private static DateTime Newest(FileSystemInfo f)
        {
            DateTime a = f.LastWriteTimeUtc;
            DateTime b = f.CreationTimeUtc;
            return a > b ? a : b;
        }

        private static CleanResult Walk(string path, string pattern, double minAgeHours, bool recurse, bool delete)
        {
            CleanResult r = new CleanResult();
            if (string.IsNullOrEmpty(path)) return r;
            if (string.IsNullOrEmpty(pattern)) pattern = "*";
            DateTime cutoff = DateTime.UtcNow.AddHours(-Math.Max(0, minAgeHours));
            try
            {
                if (File.Exists(path))
                {
                    ProcessFile(new FileInfo(path), cutoff, minAgeHours, delete, r);
                    return r;
                }
                if (!Directory.Exists(path)) return r;

                DirectoryInfo root = new DirectoryInfo(path);
                if (IsReparse(root.Attributes)) return r; // never walk into a linked root

                List<DirectoryInfo> discovered = new List<DirectoryInfo>();
                Stack<DirectoryInfo> stack = new Stack<DirectoryInfo>();
                stack.Push(root);
                while (stack.Count > 0)
                {
                    DirectoryInfo dir = stack.Pop();
                    FileInfo[] files = null;
                    try { files = dir.GetFiles(pattern); } catch { r.Failed++; }
                    if (files != null)
                    {
                        foreach (FileInfo f in files) ProcessFile(f, cutoff, minAgeHours, delete, r);
                    }
                    if (!recurse) continue;

                    DirectoryInfo[] subs = null;
                    try { subs = dir.GetDirectories(); } catch { }
                    if (subs == null) continue;
                    foreach (DirectoryInfo s in subs)
                    {
                        bool skip;
                        try { skip = IsReparse(s.Attributes); } catch { skip = true; }
                        if (skip) continue;
                        stack.Push(s);
                        discovered.Add(s);
                    }
                }

                if (delete && recurse)
                {
                    // children were discovered after their parents, so walking backwards removes leaves first
                    for (int i = discovered.Count - 1; i >= 0; i--)
                    {
                        DirectoryInfo d = discovered[i];
                        try
                        {
                            // timestamps were cached at enumeration time, before files inside were removed
                            if (minAgeHours > 0 && Newest(d) > cutoff) continue;
                            d.Delete(false); // only succeeds when empty
                        }
                        catch { }
                    }
                }
            }
            catch
            {
                r.Failed++;
            }
            return r;
        }

        private static void ProcessFile(FileInfo f, DateTime cutoff, double minAgeHours, bool delete, CleanResult r)
        {
            try
            {
                if (IsReparse(f.Attributes)) return;
                if (minAgeHours > 0 && Newest(f) > cutoff) return;
                long len = f.Length;
                if (delete)
                {
                    if ((f.Attributes & FileAttributes.ReadOnly) == FileAttributes.ReadOnly) f.Attributes = FileAttributes.Normal;
                    f.Delete();
                }
                r.Bytes += len;
                r.Files++;
            }
            catch
            {
                r.Failed++;
            }
        }

        // ------------------------------------------------------------------ Assembly resolver (LibreHardwareMonitor)
        private static string _libDir;
        private static bool _resolverOn;

        public static void RegisterResolver(string dir)
        {
            _libDir = dir;
            if (_resolverOn) return;
            _resolverOn = true;
            AppDomain.CurrentDomain.AssemblyResolve += OnResolve;
        }

        private static Assembly OnResolve(object sender, ResolveEventArgs args)
        {
            try
            {
                if (_libDir == null) return null;
                string name = new AssemblyName(args.Name).Name;
                foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies())
                {
                    try { if (a.GetName().Name == name) return a; } catch { }
                }
                string p = Path.Combine(_libDir, name + ".dll");
                if (File.Exists(p)) return Assembly.LoadFrom(p);
            }
            catch { }
            return null;
        }

        public static bool IsAssemblyLoaded(string simpleName)
        {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies())
            {
                try { if (a.GetName().Name == simpleName) return true; } catch { }
            }
            return false;
        }
    }
}
