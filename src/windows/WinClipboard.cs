using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

// Files and pictures on the Windows clipboard, and the Downloads folder.
internal static class WinClipboard
{
    private const uint CF_DIB = 8, CF_UNICODETEXT = 13, CF_HDROP = 15;
    private const long MostPixels = 100000000;

    // Writing needs a window, and threads of the host have none. It gets no messages from
    // others and is only there while something is written.
    public sealed class Owner : IDisposable
    {
        public readonly IntPtr Window = CreateWindowEx(0, "Static", "", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        public void Dispose() { if (Window != IntPtr.Zero) DestroyWindow(Window); }
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr CreateWindowEx(int extra, string type, string title, uint style, int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr parameter);
        [DllImport("user32.dll")] private static extern bool DestroyWindow(IntPtr window);
    }
    // False while another program has it open. What was copied should then be read later.
    public static bool IsFree(IntPtr owner) { if (!Open(owner)) return false; CloseClipboard(); return true; }

    public sealed class Found { public string Purpose; public Func<List<string>> Files; }

    // What a copy on this computer contains, besides text. Null if there is only text.
    // Converting a picture takes a while, so that part is left to the caller.
    public static Found Read(IntPtr owner)
    {
        uint png = RegisterClipboardFormat("PNG");
        if (IsClipboardFormatAvailable(CF_HDROP))
        {
            List<string> files = new List<string>();
            if (!Open(owner)) return null;
            try
            {
                IntPtr drop = GetClipboardData(CF_HDROP);
                if (drop != IntPtr.Zero) files = DroppedFiles(drop);
            }
            finally { CloseClipboard(); }
            return files.Count == 0 ? null : new Found { Purpose = FileOffer.Clipboard, Files = () => files };
        }
        if (IsClipboardFormatAvailable(CF_UNICODETEXT)) return null;
        bool ready = IsClipboardFormatAvailable(png);
        if (!ready && !IsClipboardFormatAvailable(CF_DIB)) return null;
        byte[] data;
        if (!Open(owner)) return null;
        try { data = Bytes(GetClipboardData(ready ? png : CF_DIB)); }
        finally { CloseClipboard(); }
        if (data == null) return null;
        return new Found
        {
            Purpose = FileOffer.Picture,
            Files = () =>
            {
                byte[] picture;
                try { picture = ready ? data : PngFromDib(data); } catch (Exception) { throw new TransferException("复制的图片无法读取。"); }
                string folder = Path.Combine(FileExchange.Store, Guid.NewGuid().ToString());
                Directory.CreateDirectory(folder);
                string file = Path.Combine(folder, "图片.png");
                File.WriteAllBytes(file, picture);
                return new List<string> { file };
            }
        };
    }

    public static void Write(IntPtr owner, string purpose, List<string> files)
    {
        if (purpose == FileOffer.Picture)
        {
            byte[] png = File.ReadAllBytes(files[0]);
            // A small file can unpack to gigabytes. Look at the size before opening it.
            long pixels = PngPixels(png);
            if (pixels <= 0) throw new TransferException("收到的图片无法打开。");
            if (pixels > MostPixels) throw new TransferException("图片太大，请改为复制图片文件。");
            byte[] dib;
            try { dib = DibFromPng(png); } catch (Exception) { throw new TransferException("收到的图片无法打开。"); }
            Put(owner, new KeyValuePair<uint, byte[]>(RegisterClipboardFormat("PNG"), png), new KeyValuePair<uint, byte[]>(CF_DIB, dib));
        }
        else
            Put(owner, new KeyValuePair<uint, byte[]>(CF_HDROP, DropList(files)),
                new KeyValuePair<uint, byte[]>(RegisterClipboardFormat("Preferred DropEffect"), new byte[] { 1, 0, 0, 0 })); // Copy, do not move.
    }

    private static void Put(IntPtr owner, params KeyValuePair<uint, byte[]>[] all)
    {
        if (!Open(owner)) throw new TransferException("无法放入剪贴板。");
        try
        {
            EmptyClipboard();
            foreach (KeyValuePair<uint, byte[]> one in all)
            {
                IntPtr memory = GlobalAlloc(0x0002, (UIntPtr)one.Value.Length);
                if (memory == IntPtr.Zero) throw new TransferException("无法放入剪贴板。");
                IntPtr p = GlobalLock(memory);
                Marshal.Copy(one.Value, 0, p, one.Value.Length);
                GlobalUnlock(memory);
                if (SetClipboardData(one.Key, memory) == IntPtr.Zero) { GlobalFree(memory); throw new TransferException("无法放入剪贴板。"); }
            }
        }
        finally { CloseClipboard(); }
    }
    private static bool Open(IntPtr owner)
    {
        for (int i = 0; i < 10; i++) { if (OpenClipboard(owner)) return true; Thread.Sleep(10); }
        return false;
    }
    private static byte[] Bytes(IntPtr memory)
    {
        if (memory == IntPtr.Zero) return null;
        ulong size = GlobalSize(memory).ToUInt64();
        if (size == 0 || size > 1000000000) return null;
        IntPtr p = GlobalLock(memory);
        if (p == IntPtr.Zero) return null;
        try { byte[] data = new byte[(int)size]; Marshal.Copy(p, data, 0, data.Length); return data; }
        finally { GlobalUnlock(memory); }
    }

    // Also for WM_DROPFILES.
    public static List<string> DroppedFiles(IntPtr drop)
    {
        List<string> files = new List<string>();
        uint count = DragQueryFile(drop, 0xFFFFFFFF, null, 0);
        for (uint i = 0; i < count; i++)
        {
            StringBuilder name = new StringBuilder((int)DragQueryFile(drop, i, null, 0) + 1);
            if (DragQueryFile(drop, i, name, (uint)name.Capacity) > 0) files.Add(name.ToString());
        }
        return files;
    }
    // DROPFILES: where the names start, a point, two flags, then the names.
    public static byte[] DropList(List<string> files)
    {
        byte[] names = Encoding.Unicode.GetBytes(string.Join("\0", files) + "\0\0"), all = new byte[20 + names.Length];
        all[0] = 20; all[16] = 1; // Unicode
        Buffer.BlockCopy(names, 0, all, 20, names.Length);
        return all;
    }

    public static long PngPixels(byte[] png)
    {
        byte[] start = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52 };
        if (png.Length < 33) return 0;
        for (int i = 0; i < start.Length; i++) if (png[i] != start[i]) return 0;
        long w = ((long)png[16] << 24) | ((long)png[17] << 16) | ((long)png[18] << 8) | png[19], h = ((long)png[20] << 24) | ((long)png[21] << 16) | ((long)png[22] << 8) | png[23];
        return w < 1 || h < 1 || w > int.MaxValue || h > int.MaxValue ? 0 : w * h;
    }
    public static byte[] PngFromDib(byte[] dib)
    {
        // A bitmap file is the same with a header that says where the pixels start.
        int header = BitConverter.ToInt32(dib, 0), bits = BitConverter.ToInt16(dib, 14), compression = BitConverter.ToInt32(dib, 16), colors = BitConverter.ToInt32(dib, 32);
        if (header < 40 || header > 1000 || colors < 0 || colors > 256) throw new InvalidDataException();
        if (Math.Abs((long)BitConverter.ToInt32(dib, 4)) * Math.Abs((long)BitConverter.ToInt32(dib, 8)) > MostPixels) throw new InvalidDataException();
        int table = (bits <= 8 ? (colors == 0 ? 1 << bits : colors) : colors) * 4 + (header == 40 && compression == 3 ? 12 : 0);
        byte[] file = new byte[14 + dib.Length];
        file[0] = 0x42; file[1] = 0x4D;
        Buffer.BlockCopy(BitConverter.GetBytes(file.Length), 0, file, 2, 4);
        Buffer.BlockCopy(BitConverter.GetBytes(14 + header + table), 0, file, 10, 4);
        Buffer.BlockCopy(dib, 0, file, 14, dib.Length);
        using (MemoryStream from = new MemoryStream(file)) using (Bitmap picture = new Bitmap(from)) using (MemoryStream to = new MemoryStream())
        {
            picture.Save(to, ImageFormat.Png);
            return to.ToArray();
        }
    }
    // 24 bits on white, which every program can read.
    public static byte[] DibFromPng(byte[] png)
    {
        using (MemoryStream from = new MemoryStream(png)) using (Bitmap picture = new Bitmap(from)) using (Bitmap flat = new Bitmap(picture.Width, picture.Height, PixelFormat.Format24bppRgb))
        {
            using (Graphics g = Graphics.FromImage(flat)) { g.Clear(Color.White); g.DrawImage(picture, new Rectangle(0, 0, flat.Width, flat.Height)); }
            int row = (flat.Width * 3 + 3) & ~3;
            byte[] dib = new byte[checked(40 + row * flat.Height)];
            Buffer.BlockCopy(new int[] { 40, flat.Width, flat.Height, 1 | 24 << 16, 0, row * flat.Height, 0, 0, 0, 0 }, 0, dib, 0, 40);
            BitmapData data = flat.LockBits(new Rectangle(0, 0, flat.Width, flat.Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
            try { for (int y = 0; y < flat.Height; y++) Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), dib, 40 + (flat.Height - 1 - y) * row, flat.Width * 3); }
            finally { flat.UnlockBits(data); }
            return dib;
        }
    }

    public static string Downloads()
    {
        IntPtr p;
        Guid downloads = new Guid("374DE290-123F-4565-9164-39C4925E467B");
        if (SHGetKnownFolderPath(ref downloads, 0, IntPtr.Zero, out p) == 0) { try { return Marshal.PtrToStringUni(p); } finally { Marshal.FreeCoTaskMem(p); } }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }
    // Moves dropped files without replacing anything.
    public static void MoveInto(string folder, List<string> files)
    {
        try
        {
            Directory.CreateDirectory(folder);
            foreach (string file in files)
            {
                string first = Path.GetFileName(file), target = Path.Combine(folder, first);
                for (int n = 2; File.Exists(target) || Directory.Exists(target); n++) target = Path.Combine(folder, FileSource.Numbered(first, n));
                if (File.Exists(file)) File.Move(file, target);
                else
                {
                    try { Directory.Move(file, target); }
                    catch (IOException) { CopyFolder(file, target); Directory.Delete(file, true); } // on another drive
                }
            }
        }
        catch (Exception e) { throw new TransferException("无法存到「下载」：" + e.Message); }
    }
    private static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (string f in Directory.GetFiles(from)) File.Copy(f, Path.Combine(to, Path.GetFileName(f)));
        foreach (string d in Directory.GetDirectories(from)) CopyFolder(d, Path.Combine(to, Path.GetFileName(d)));
    }

    [DllImport("user32.dll")] private static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] private static extern bool EmptyClipboard();
    [DllImport("user32.dll")] private static extern bool IsClipboardFormatAvailable(uint format);
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardData(uint format);
    [DllImport("user32.dll")] private static extern IntPtr SetClipboardData(uint format, IntPtr memory);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern uint RegisterClipboardFormat(string name);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalAlloc(uint flags, UIntPtr size);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalFree(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr memory);
    [DllImport("kernel32.dll")] private static extern UIntPtr GlobalSize(IntPtr memory);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern uint DragQueryFile(IntPtr drop, uint index, StringBuilder name, uint size);
    [DllImport("shell32.dll")] private static extern int SHGetKnownFolderPath(ref Guid id, uint flags, IntPtr token, out IntPtr path);
}
