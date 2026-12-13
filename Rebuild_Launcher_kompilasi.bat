@echo off
setlocal
cd /d "%~dp0"
set "LAUNCHER_BAT_PATH=%~f0"
set "LAUNCHER_ROOT_DIR=%~dp0"
set "LAUNCHER_GUI_EXE=%~dp0Launcher_kompilasi.exe"
set "LAUNCH_AFTER=0"
set "NO_PAUSE=0"

for %%A in (%*) do (
    if /i "%%~A"=="--launch" set "LAUNCH_AFTER=1"
    if /i "%%~A"=="/launch" set "LAUNCH_AFTER=1"
    if /i "%%~A"=="--no-pause" set "NO_PAUSE=1"
    if /i "%%~A"=="/no-pause" set "NO_PAUSE=1"
)

echo ============================================================
echo   Kompilasi Ulang GUI Compiler: Launcher_kompilasi.exe
echo ============================================================
echo.

powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -Command "$code = [System.IO.File]::ReadAllText($env:LAUNCHER_BAT_PATH, [System.Text.Encoding]::UTF8); $marker = '<#PS_GUI_START' + '#>'; $idx = $code.IndexOf($marker); if ($idx -ge 0) { Invoke-Expression $code.Substring($idx + $marker.Length) }"
set "EXIT_CODE=%errorlevel%"

if "%NO_PAUSE%"=="0" pause
exit /b %EXIT_CODE%

<#PS_GUI_START#>
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

try {
    $csharpSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

namespace PS3LauncherCompiler
{
    public class LangItem
    {
        public string Display { get; set; }
        public ushort LangId { get; set; }
        public LangItem(string display, ushort langId)
        {
            Display = display;
            LangId = langId;
        }
        public override string ToString() { return Display; }
    }

    public enum GameSourceMode
    {
        DiscFolder,
        InstalledPkg,
        CustomPath
    }

    public class TemplateCapabilities
    {
        public bool HasGamePath { get; set; }
        public bool HasArgsLine { get; set; }
        public bool HasGamepadQuit { get; set; }
    }

    public static class ParamSfoHelper
    {
        public static string TryReadTitle(string sfoPath)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(sfoPath) || !File.Exists(sfoPath)) return null;
                byte[] data = File.ReadAllBytes(sfoPath);
                if (data.Length < 20) return null;
                // Magic: 0x00 'P' 'S' 'F'
                if (data[0] != 0x00 || data[1] != 0x50 || data[2] != 0x53 || data[3] != 0x46) return null;

                uint keyTableStart = BitConverter.ToUInt32(data, 8);
                uint dataTableStart = BitConverter.ToUInt32(data, 12);
                uint entryCount = BitConverter.ToUInt32(data, 16);
                if (keyTableStart >= data.Length || dataTableStart >= data.Length) return null;

                for (uint i = 0; i < entryCount; i++)
                {
                    int entryOffset = 20 + (int)(i * 16);
                    if (entryOffset + 16 > data.Length) break;

                    ushort keyRel = BitConverter.ToUInt16(data, entryOffset);
                    ushort fmt = BitConverter.ToUInt16(data, entryOffset + 2);
                    uint valLen = BitConverter.ToUInt32(data, entryOffset + 4);
                    uint valRel = BitConverter.ToUInt32(data, entryOffset + 12);

                    int keyPos = (int)keyTableStart + keyRel;
                    if (keyPos < 0 || keyPos >= data.Length) continue;
                    int keyEnd = keyPos;
                    while (keyEnd < data.Length && data[keyEnd] != 0) keyEnd++;
                    string keyName = Encoding.ASCII.GetString(data, keyPos, keyEnd - keyPos);

                    if (string.Equals(keyName, "TITLE", StringComparison.OrdinalIgnoreCase))
                    {
                        if (fmt == 0x0004 || fmt == 0x0204)
                        {
                            int valPos = (int)dataTableStart + (int)valRel;
                            int safeLen = Math.Min((int)valLen, data.Length - valPos);
                            if (valPos >= 0 && safeLen > 0)
                            {
                                string raw = Encoding.UTF8.GetString(data, valPos, safeLen).TrimEnd('\0');
                                raw = Regex.Replace(raw, @"\s+", " ").Trim();
                                if (!string.IsNullOrEmpty(raw)) return raw;
                            }
                        }
                    }
                }
            }
            catch { }
            return null;
        }
    }

    public static class NativeMethods
    {
        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern IntPtr BeginUpdateResource(string pFileName, bool bDeleteExistingResources);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool UpdateResource(IntPtr hUpdate, IntPtr lpType, IntPtr lpName, ushort wLanguage, byte[] lpData, uint cbData);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool EndUpdateResource(IntPtr hUpdate, bool fDiscard);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern uint PrivateExtractIcons(string lpszFile, int nIconIndex, int cxIcon, int cyIcon, IntPtr[] phicon, uint[] piconid, uint nIcons, uint flags);

        [DllImport("user32.dll")]
        public static extern bool DestroyIcon(IntPtr hIcon);
    }

    public static class IconHelper
    {
        public static readonly int[] MultiResSizes = new int[] { 16, 24, 32, 48, 64, 128, 256 };

        private static byte[] EncodeBmpDibEntry(Bitmap bmp)
        {
            int w = bmp.Width;
            int h = bmp.Height;
            int andStride = ((w + 31) / 32) * 4;
            int xorSize = w * h * 4;
            int andSize = andStride * h;

            BitmapData bd = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try
            {
                int stride = Math.Abs(bd.Stride);
                byte[] pixels = new byte[stride * h];
                Marshal.Copy(bd.Scan0, pixels, 0, pixels.Length);

                using (MemoryStream ms = new MemoryStream())
                using (BinaryWriter bw = new BinaryWriter(ms))
                {
                    // BITMAPINFOHEADER (40 bytes)
                    bw.Write((uint)40);
                    bw.Write((int)w);
                    bw.Write((int)(h * 2)); // XOR + AND height
                    bw.Write((ushort)1);
                    bw.Write((ushort)32);
                    bw.Write((uint)0); // BI_RGB
                    bw.Write((uint)(xorSize + andSize));
                    bw.Write((int)0);
                    bw.Write((int)0);
                    bw.Write((uint)0);
                    bw.Write((uint)0);

                    // XOR mask: bottom-up 32bpp BGRA
                    for (int y = h - 1; y >= 0; y--)
                    {
                        int rowOffset = y * stride;
                        bw.Write(pixels, rowOffset, w * 4);
                    }

                    // AND mask: bottom-up 1bpp (1 = transparent when alpha == 0)
                    byte[] andRow = new byte[andStride];
                    for (int y = h - 1; y >= 0; y--)
                    {
                        Array.Clear(andRow, 0, andRow.Length);
                        int rowOffset = y * stride;
                        for (int x = 0; x < w; x++)
                        {
                            byte alpha = pixels[rowOffset + (x * 4) + 3];
                            if (alpha == 0)
                            {
                                andRow[x >> 3] |= (byte)(0x80 >> (x & 7));
                            }
                        }
                        bw.Write(andRow);
                    }
                    return ms.ToArray();
                }
            }
            finally
            {
                bmp.UnlockBits(bd);
            }
        }

        public static void ConvertImageToMultiResIco(string imagePath, string icoOutputPath)
        {
            using (Image src = LoadSourceImage(imagePath))
            {
                List<byte[]> payloads = new List<byte[]>();
                foreach (int size in MultiResSizes)
                {
                    using (Bitmap bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb))
                    {
                        using (Graphics g = Graphics.FromImage(bmp))
                        {
                            g.Clear(Color.Transparent);
                            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                            g.SmoothingMode = SmoothingMode.HighQuality;
                            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                            g.CompositingQuality = CompositingQuality.HighQuality;

                            float ratio = Math.Min((float)size / src.Width, (float)size / src.Height);
                            int w = Math.Max(1, (int)Math.Round(src.Width * ratio));
                            int h = Math.Max(1, (int)Math.Round(src.Height * ratio));
                            int x = (size - w) / 2;
                            int y = (size - h) / 2;
                            g.DrawImage(src, x, y, w, h);
                        }

                        // Hybrid ICO: DIB/BMP for <= 48 px (maximum legacy compatibility), PNG for >= 64 px
                        if (size <= 48)
                        {
                            payloads.Add(EncodeBmpDibEntry(bmp));
                        }
                        else
                        {
                            using (MemoryStream ms = new MemoryStream())
                            {
                                bmp.Save(ms, ImageFormat.Png);
                                payloads.Add(ms.ToArray());
                            }
                        }
                    }
                }

                using (FileStream fs = new FileStream(icoOutputPath, FileMode.Create, FileAccess.Write))
                using (BinaryWriter bw = new BinaryWriter(fs))
                {
                    bw.Write((ushort)0); // Reserved
                    bw.Write((ushort)1); // Type: 1 = ICO
                    bw.Write((ushort)MultiResSizes.Length);

                    int offset = 6 + (16 * MultiResSizes.Length);
                    for (int i = 0; i < MultiResSizes.Length; i++)
                    {
                        int s = MultiResSizes[i];
                        bw.Write((byte)(s >= 256 ? 0 : s));
                        bw.Write((byte)(s >= 256 ? 0 : s));
                        bw.Write((byte)0);  // Color palette count
                        bw.Write((byte)0);  // Reserved
                        bw.Write((ushort)1); // Color planes
                        bw.Write((ushort)32); // Bits per pixel
                        bw.Write((uint)payloads[i].Length);
                        bw.Write((uint)offset);
                        offset += payloads[i].Length;
                    }

                    foreach (byte[] payload in payloads)
                    {
                        bw.Write(payload);
                    }
                }
            }
        }

        public static Image LoadSourceImage(string filePath)
        {
            string ext = (Path.GetExtension(filePath) ?? "").ToLowerInvariant();
            if (ext == ".ico")
            {
                IntPtr[] hIcons = new IntPtr[1];
                uint[] ids = new uint[1];
                uint count = NativeMethods.PrivateExtractIcons(filePath, 0, 256, 256, hIcons, ids, 1, 0);
                if (count > 0 && hIcons[0] != IntPtr.Zero)
                {
                    try
                    {
                        using (Icon ic = Icon.FromHandle(hIcons[0]))
                        {
                            return new Bitmap(ic.ToBitmap());
                        }
                    }
                    finally
                    {
                        NativeMethods.DestroyIcon(hIcons[0]);
                    }
                }
                using (Icon icFallback = new Icon(filePath, 256, 256))
                {
                    return new Bitmap(icFallback.ToBitmap());
                }
            }

            byte[] bytes = File.ReadAllBytes(filePath);
            using (MemoryStream ms = new MemoryStream(bytes))
            using (Image tmp = Image.FromStream(ms))
            {
                return new Bitmap(tmp);
            }
        }
    }

    public static class VersionResourceHelper
    {
        private static void Align4(BinaryWriter bw)
        {
            while (bw.BaseStream.Position % 4 != 0)
            {
                bw.Write((byte)0);
            }
        }

        private static byte[] BuildVersionBlock(string key, ushort type, byte[] valueBytes, List<byte[]> children)
        {
            using (MemoryStream ms = new MemoryStream())
            using (BinaryWriter bw = new BinaryWriter(ms))
            {
                bw.Write((ushort)0); // wLength placeholder
                bw.Write((ushort)(type == 1 ? (valueBytes.Length / 2) : valueBytes.Length));
                bw.Write(type); // 0 = binary, 1 = text
                bw.Write(Encoding.Unicode.GetBytes(key + "\0"));
                Align4(bw);

                if (valueBytes != null && valueBytes.Length > 0)
                {
                    bw.Write(valueBytes);
                    Align4(bw);
                }

                if (children != null)
                {
                    foreach (byte[] child in children)
                    {
                        Align4(bw);
                        bw.Write(child);
                    }
                }

                byte[] result = ms.ToArray();
                ushort len = (ushort)result.Length;
                result[0] = (byte)(len & 0xFF);
                result[1] = (byte)((len >> 8) & 0xFF);
                return result;
            }
        }

        private static byte[] BuildStringEntry(string key, string val)
        {
            byte[] valBytes = Encoding.Unicode.GetBytes((val ?? "") + "\0");
            return BuildVersionBlock(key, 1, valBytes, null);
        }

        private static Version ParseNumericVersion(string input)
        {
            if (string.IsNullOrWhiteSpace(input)) return new Version(1, 0, 0, 0);
            Match m = Regex.Match(input.Trim(), @"(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:\.(\d+))?");
            if (!m.Success) return new Version(1, 0, 0, 0);

            int major = ClampUShort(m.Groups[1].Value);
            int minor = m.Groups[2].Success ? ClampUShort(m.Groups[2].Value) : 0;
            int build = m.Groups[3].Success ? ClampUShort(m.Groups[3].Value) : 0;
            int rev   = m.Groups[4].Success ? ClampUShort(m.Groups[4].Value) : 0;
            return new Version(major, minor, build, rev);
        }

        private static int ClampUShort(string s)
        {
            int v;
            if (!int.TryParse(s, out v) || v < 0) return 0;
            return v > 65535 ? 65535 : v;
        }

        public static string NormalizeFourPartVersion(string input)
        {
            Version v = ParseNumericVersion(input);
            return string.Format("{0}.{1}.{2}.{3}", v.Major, v.Minor, v.Build, v.Revision);
        }

        public static void UpdateExeVersionInfo(
            string exePath,
            ushort langId,
            string fileDescription,
            string fileVersion,
            string productName,
            string productVersion,
            string copyright,
            string companyName,
            string originalFilename,
            string comments)
        {
            Version fv = ParseNumericVersion(fileVersion);
            uint fvMS = (uint)((fv.Major << 16) | (fv.Minor & 0xFFFF));
            uint fvLS = (uint)((fv.Build << 16) | (fv.Revision & 0xFFFF));

            Version pv = ParseNumericVersion(string.IsNullOrWhiteSpace(productVersion) ? fileVersion : productVersion);
            uint pvMS = (uint)((pv.Major << 16) | (pv.Minor & 0xFFFF));
            uint pvLS = (uint)((pv.Build << 16) | (pv.Revision & 0xFFFF));

            byte[] fixedInfo;
            using (MemoryStream ms = new MemoryStream())
            using (BinaryWriter bw = new BinaryWriter(ms))
            {
                bw.Write((uint)0xFEEF04BD); // dwSignature
                bw.Write((uint)0x00010000); // dwStrucVersion
                bw.Write(fvMS);
                bw.Write(fvLS);
                bw.Write(pvMS);
                bw.Write(pvLS);
                bw.Write((uint)0x3F);       // dwFileFlagsMask
                bw.Write((uint)0);          // dwFileFlags
                bw.Write((uint)0x00040004); // dwFileOS = VOS_NT_WINDOWS32
                bw.Write((uint)0x00000001); // dwFileType = VFT_APP (Aplikasi)
                bw.Write((uint)0);          // dwFileSubtype
                bw.Write((uint)0);          // dwFileDateMS
                bw.Write((uint)0);          // dwFileDateLS
                fixedInfo = ms.ToArray();
            }

            string langCp = string.Format("{0:X4}04B0", langId);
            var stringEntries = new List<byte[]>
            {
                BuildStringEntry("Comments", comments ?? ""),
                BuildStringEntry("CompanyName", companyName ?? ""),
                BuildStringEntry("FileDescription", fileDescription ?? ""),
                BuildStringEntry("FileVersion", string.IsNullOrWhiteSpace(fileVersion) ? "1.0.0.0" : fileVersion.Trim()),
                BuildStringEntry("InternalName", originalFilename ?? ""),
                BuildStringEntry("LegalCopyright", copyright ?? ""),
                BuildStringEntry("OriginalFilename", originalFilename ?? ""),
                BuildStringEntry("ProductName", productName ?? ""),
                BuildStringEntry("ProductVersion", string.IsNullOrWhiteSpace(productVersion) ? "1.0.0.0" : productVersion.Trim())
            };

            byte[] stringTable = BuildVersionBlock(langCp, 1, new byte[0], stringEntries);
            byte[] stringFileInfo = BuildVersionBlock("StringFileInfo", 1, new byte[0], new List<byte[]> { stringTable });

            byte[] transVal = new byte[4];
            transVal[0] = (byte)(langId & 0xFF);
            transVal[1] = (byte)((langId >> 8) & 0xFF);
            transVal[2] = 0xB0; // 0x04B0 = 1200 (Unicode UTF-16LE)
            transVal[3] = 0x04;
            byte[] varEntry = BuildVersionBlock("Translation", 0, transVal, null);
            byte[] varFileInfo = BuildVersionBlock("VarFileInfo", 1, new byte[0], new List<byte[]> { varEntry });

            byte[] vsVersionInfo = BuildVersionBlock("VS_VERSION_INFO", 0, fixedInfo, new List<byte[]> { stringFileInfo, varFileInfo });

            int maxRetries = 6;
            for (int attempt = 1; attempt <= maxRetries; attempt++)
            {
                IntPtr hUpdate = NativeMethods.BeginUpdateResource(exePath, false);
                if (hUpdate == IntPtr.Zero)
                {
                    int err = Marshal.GetLastWin32Error();
                    if (attempt < maxRetries && (err == 5 || err == 32))
                    {
                        Thread.Sleep(200);
                        continue;
                    }
                    throw new Exception("BeginUpdateResource gagal (Win32 Error " + err + ").");
                }

                bool discard = true;
                try
                {
                    if (langId != 0)
                    {
                        NativeMethods.UpdateResource(hUpdate, (IntPtr)16, (IntPtr)1, 0, null, 0);
                    }
                    if (!NativeMethods.UpdateResource(hUpdate, (IntPtr)16, (IntPtr)1, langId, vsVersionInfo, (uint)vsVersionInfo.Length))
                    {
                        int err = Marshal.GetLastWin32Error();
                        throw new Exception("UpdateResource gagal (Win32 Error " + err + ").");
                    }
                    discard = false;
                }
                finally
                {
                    if (!NativeMethods.EndUpdateResource(hUpdate, discard))
                    {
                        int err = Marshal.GetLastWin32Error();
                        if (!discard)
                        {
                            if (attempt >= maxRetries || (err != 5 && err != 32))
                            {
                                throw new Exception("EndUpdateResource gagal (Win32 Error " + err + ").");
                            }
                        }
                    }
                }

                if (!discard) break;
                Thread.Sleep(200);
            }
        }
    }

    public static class PresetConfig
    {
        private static string ConfigPath
        {
            get
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PS3LauncherCompiler");
                return Path.Combine(dir, "settings.ini");
            }
        }

        public static Dictionary<string, string> Load()
        {
            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                if (!File.Exists(ConfigPath)) return dict;
                foreach (string line in File.ReadAllLines(ConfigPath, Encoding.UTF8))
                {
                    int eq = line.IndexOf('=');
                    if (eq > 0)
                    {
                        string k = line.Substring(0, eq).Trim();
                        string v = line.Substring(eq + 1);
                        dict[k] = v;
                    }
                }
            }
            catch { }
            return dict;
        }

        public static void Save(Dictionary<string, string> dict)
        {
            try
            {
                string path = ConfigPath;
                string dir = Path.GetDirectoryName(path);
                if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
                var sb = new StringBuilder();
                foreach (var kv in dict)
                {
                    sb.Append(kv.Key).Append('=').AppendLine((kv.Value ?? "").Replace("\r", "").Replace("\n", " "));
                }
                File.WriteAllText(path, sb.ToString(), Encoding.UTF8);
            }
            catch { }
        }
    }

    public static class LauncherCompilerCore
    {
        private static readonly Regex GamePathRegex = new Regex(
            @"(string\s+gamePath\s*=\s*Path\.Combine\s*\(\s*baseDir\s*,\s*)@?""[^""]*""(\s*\)\s*;)",
            RegexOptions.Multiline);

        private static readonly Regex ArgsLineRegex = new Regex(
            @"startInfo\.Arguments\s*=\s*string\.Format\s*\(\s*""\\""\{0\}\\""[^""]*""\s*,\s*(gamePath|vshPath)\s*\)\s*;",
            RegexOptions.Multiline);

        private static readonly Regex GamepadUsingHeaderRegex = new Regex(
            @"using\s*\(\s*Process\s+rpcs3Process\s*=\s*Process\.Start\s*\(\s*startInfo\s*\)\s*\)",
            RegexOptions.Multiline);

        public static string FindCscPath()
        {
            string csc64 = @"C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe";
            if (File.Exists(csc64)) return csc64;
            string csc32 = @"C:\Windows\Microsoft.NET\Framework\v4.0.30319\csc.exe";
            if (File.Exists(csc32)) return csc32;
            return null;
        }

        private const string EmbeddedGameLauncherCsB64 =
            "dXNpbmcgU3lzdGVtOw0KdXNpbmcgU3lzdGVtLkRpYWdub3N0aWNzOw0KdXNpbmcgU3lzdGVtLklPOw0KdXNpbmcgU3lzdGVtLlJ1bnRpbWUuSW50ZXJvcFNlcnZpY2VzOw0KdXNpbmcgU3lzdGVtLlRocmVhZGluZzsNCnVzaW5nIFN5c3RlbS5XaW5kb3dzLkZvcm1zOw0KDQpjbGFzcyBSUENTM0xhdW5jaGVyDQp7DQogICAgLy8gU3RydWt0dXIgZGF0YSBYSW5wdXQgV2luZG93cw0KICAgIFtTdHJ1Y3RMYXlvdXQoTGF5b3V0S2luZC5TZXF1ZW50aWFsKV0NCiAgICBzdHJ1Y3QgWElOUFVUX0dBTUVQQUQNCiAgICB7DQogICAgICAgIHB1YmxpYyB1c2hvcnQgd0J1dHRvbnM7DQogICAgICAgIHB1YmxpYyBieXRlIGJMZWZ0VHJpZ2dlcjsNCiAgICAgICAgcHVibGljIGJ5dGUgYlJpZ2h0VHJpZ2dlcjsNCiAgICAgICAgcHVibGljIHNob3J0IHNUaHVtYkxYOw0KICAgICAgICBwdWJsaWMgc2hvcnQgc1RodW1iTFk7DQogICAgICAgIHB1YmxpYyBzaG9ydCBzVGh1bWJSWDsNCiAgICAgICAgcHVibGljIHNob3J0IHNUaHVtYlJZOw0KICAgIH0NCg0KICAgIFtTdHJ1Y3RMYXlvdXQoTGF5b3V0S2luZC5TZXF1ZW50aWFsKV0NCiAgICBzdHJ1Y3QgWElOUFVUX1NUQVRFDQogICAgew0KICAgICAgICBwdWJsaWMgdWludCBkd1BhY2tldE51bWJlcjsNCiAgICAgICAgcHVibGljIFhJTlBVVF9HQU1FUEFEIEdhbWVwYWQ7DQogICAgfQ0KDQogICAgLy8gTWVuZ2d1bmFrYW4gWElucHV0IGJhd2FhbiBXaW5kb3dzICh4aW5wdXQxXzQuZGxsIC8geGlucHV0OV8xXzAuZGxsKQ0KICAgIFtEbGxJbXBvcnQoInhpbnB1dDlfMV8wLmRsbCIpXQ0KICAgIHByaXZhdGUgc3RhdGljIGV4dGVybiB1aW50IFhJbnB1dEdldFN0YXRlKHVpbnQgZHdVc2VySW5kZXgsIHJlZiBYSU5QVVRfU1RBVEUgcFN0YXRlKTsNCg0KICAgIC8vIE1hc2sgYml0IHRvbWJvbCBYSW5wdXQ6IFN0YXJ0ID0gMHgwMDEwLCBCYWNrL1NlbGVjdCA9IDB4MDAyMA0KICAgIHByaXZhdGUgY29uc3QgdXNob3J0IEJVVFRPTl9TVEFSVCA9IDB4MDAxMDsNCiAgICBwcml2YXRlIGNvbnN0IHVzaG9ydCBCVVRUT05fU0VMRUNUID0gMHgwMDIwOw0KICAgIHByaXZhdGUgY29uc3QgdXNob3J0IENPTUJPX1FVSVQgPSBCVVRUT05fU1RBUlQgfCBCVVRUT05fU0VMRUNUOw0KDQogICAgc3RhdGljIHZvaWQgTWFpbigpDQogICAgew0KICAgICAgICBzdHJpbmcgYmFzZURpciA9IEFwcERvbWFpbi5DdXJyZW50RG9tYWluLkJhc2VEaXJlY3Rvcnk7DQogICAgICAgIHN0cmluZyBycGNzM1BhdGggPSBQYXRoLkNvbWJpbmUoYmFzZURpciwgInJwY3MzLmV4ZSIpOw0KICAgICAgICBzdHJpbmcgZ2FtZVBhdGggPSBQYXRoLkNvbWJpbmUoYmFzZURpciwgQCJnYW1lc1xNeURpc2NGb2xkZXJcUFMzX0dBTUVcVVNSRElSXEVCT09ULkJJTiIpOw0KDQogICAgICAgIGlmICghRmlsZS5FeGlzdHMocnBjczNQYXRoKSB8fCAhRmlsZS5FeGlzdHMoZ2FtZVBhdGgpKQ0KICAgICAgICB7DQogICAgICAgICAgICBNZXNzYWdlQm94LlNob3coIkZpbGUgcnBjczMuZXhlIGF0YXUgZ2FtZSB0aWRhayBkaXRlbXVrYW4uIiwgIkxhdW5jaGVyIEVycm9yIiwgTWVzc2FnZUJveEJ1dHRvbnMuT0ssIE1lc3NhZ2VCb3hJY29uLkVycm9yKTsNCiAgICAgICAgICAgIHJldHVybjsNCiAgICAgICAgfQ0KDQogICAgICAgIFByb2Nlc3NTdGFydEluZm8gc3RhcnRJbmZvID0gbmV3IFByb2Nlc3NTdGFydEluZm8oKTsNCiAgICAgICAgc3RhcnRJbmZvLkZpbGVOYW1lID0gcnBjczNQYXRoOw0KICAgICAgICBzdGFydEluZm8uQXJndW1lbnRzID0gc3RyaW5nLkZvcm1hdCgiXCJ7MH1cIiAtLW5vLWd1aSAtLWZ1bGxzY3JlZW4iLCBnYW1lUGF0aCk7DQogICAgICAgIHN0YXJ0SW5mby5Xb3JraW5nRGlyZWN0b3J5ID0gYmFzZURpcjsNCiAgICAgICAgc3RhcnRJbmZvLlVzZVNoZWxsRXhlY3V0ZSA9IGZhbHNlOw0KDQogICAgICAgIHRyeQ0KICAgICAgICB7DQogICAgICAgICAgICB1c2luZyAoUHJvY2VzcyBycGNzM1Byb2Nlc3MgPSBQcm9jZXNzLlN0YXJ0KHN0YXJ0SW5mbykpDQogICAgICAgICAgICB7DQogICAgICAgICAgICAgICAgWElOUFVUX1NUQVRFIHN0YXRlID0gbmV3IFhJTlBVVF9TVEFURSgpOw0KDQogICAgICAgICAgICAgICAgd2hpbGUgKCFycGNzM1Byb2Nlc3MuSGFzRXhpdGVkKQ0KICAgICAgICAgICAgICAgIHsNCiAgICAgICAgICAgICAgICAgICAgLy8gTWVtZXJpa3NhIHN0aWsgcGFkYSBzbG90IFBsYXllciAxIChpbmRleCAwKQ0KICAgICAgICAgICAgICAgICAgICBpZiAoWElucHV0R2V0U3RhdGUoMCwgcmVmIHN0YXRlKSA9PSAwKQ0KICAgICAgICAgICAgICAgICAgICB7DQogICAgICAgICAgICAgICAgICAgICAgICAvLyBKaWthIHRvbWJvbCBTZWxlY3QgZGFuIFN0YXJ0IGRpdGVrYW4gYmVyc2FtYWFuDQogICAgICAgICAgICAgICAgICAgICAgICBpZiAoKHN0YXRlLkdhbWVwYWQud0J1dHRvbnMgJiBDT01CT19RVUlUKSA9PSBDT01CT19RVUlUKQ0KICAgICAgICAgICAgICAgICAgICAgICAgew0KICAgICAgICAgICAgICAgICAgICAgICAgICAgIHJwY3MzUHJvY2Vzcy5LaWxsKCk7DQogICAgICAgICAgICAgICAgICAgICAgICAgICAgYnJlYWs7DQogICAgICAgICAgICAgICAgICAgICAgICB9DQogICAgICAgICAgICAgICAgICAgIH0NCiAgICAgICAgICAgICAgICAgICAgVGhyZWFkLlNsZWVwKDEwMCk7DQogICAgICAgICAgICAgICAgfQ0KICAgICAgICAgICAgfQ0KICAgICAgICB9DQogICAgICAgIGNhdGNoIChFeGNlcHRpb24gZXgpDQogICAgICAgIHsNCiAgICAgICAgICAgIE1lc3NhZ2VCb3guU2hvdygiR2FnYWwgbWVuamFsYW5rYW4gUlBDUzM6XG4iICsgZXguTWVzc2FnZSwgIkxhdW5jaGVyIEVycm9yIiwgTWVzc2FnZUJveEJ1dHRvbnMuT0ssIE1lc3NhZ2VCb3hJY29uLkVycm9yKTsNCiAgICAgICAgfQ0KICAgIH0NCn0=";

        private const string EmbeddedXmbLauncherCsB64 =
            "dXNpbmcgU3lzdGVtOw0KdXNpbmcgU3lzdGVtLkRpYWdub3N0aWNzOw0KdXNpbmcgU3lzdGVtLklPOw0KdXNpbmcgU3lzdGVtLldpbmRvd3MuRm9ybXM7DQoNCmNsYXNzIFJQQ1MzWE1CTGF1bmNoZXINCnsNCiAgICBzdGF0aWMgdm9pZCBNYWluKCkNCiAgICB7DQogICAgICAgIC8vIFRpdGlrIGFjdWFuIHJlbGF0aWY6IGZvbGRlciB0ZW1wYXQgZmlsZSAuZXhlIGxhdW5jaGVyIGJlcmFkYQ0KICAgICAgICBzdHJpbmcgYmFzZURpciA9IEFwcERvbWFpbi5DdXJyZW50RG9tYWluLkJhc2VEaXJlY3Rvcnk7DQogICAgICAgIA0KICAgICAgICAvLyBQYXRoIHJlbGF0aWYga2UgcnBjczMuZXhlIGRhbiBtb2R1bCBzaXN0ZW0gWE1CICh2c2guc2VsZikNCiAgICAgICAgc3RyaW5nIHJwY3MzUGF0aCA9IFBhdGguQ29tYmluZShiYXNlRGlyLCAicnBjczMuZXhlIik7DQogICAgICAgIHN0cmluZyB2c2hQYXRoID0gUGF0aC5Db21iaW5lKGJhc2VEaXIsIEAiZGV2X2ZsYXNoXHZzaFxtb2R1bGVcdnNoLnNlbGYiKTsNCg0KICAgICAgICAvLyBWYWxpZGFzaSBrZWJlcmFkYWFuIHJwY3MzLmV4ZQ0KICAgICAgICBpZiAoIUZpbGUuRXhpc3RzKHJwY3MzUGF0aCkpDQogICAgICAgIHsNCiAgICAgICAgICAgIE1lc3NhZ2VCb3guU2hvdygiRmlsZSBycGNzMy5leGUgdGlkYWsgZGl0ZW11a2FuIGRpOlxuIiArIHJwY3MzUGF0aCwgIkxhdW5jaGVyIEVycm9yIiwgTWVzc2FnZUJveEJ1dHRvbnMuT0ssIE1lc3NhZ2VCb3hJY29uLkVycm9yKTsNCiAgICAgICAgICAgIHJldHVybjsNCiAgICAgICAgfQ0KDQogICAgICAgIC8vIFZhbGlkYXNpIGtlYmVyYWRhYW4gdnNoLnNlbGYgKG1lbWFzdGlrYW4gZmlybXdhcmUgUFMzIHN1ZGFoIHRlcnBhc2FuZykNCiAgICAgICAgaWYgKCFGaWxlLkV4aXN0cyh2c2hQYXRoKSkNCiAgICAgICAgew0KICAgICAgICAgICAgTWVzc2FnZUJveC5TaG93KCJGaWxlIHZzaC5zZWxmIHRpZGFrIGRpdGVtdWthbiBkaTpcbiIgKyB2c2hQYXRoICsgIlxuXG5QYXN0aWthbiBBbmRhIHN1ZGFoIG1lbmdpbnN0YWwgZmlybXdhcmUgUFMzIChQUzNVUERBVC5QVVApIGRpIFJQQ1MzLiIsICJGaXJtd2FyZSBCZWx1bSBUZXJwYXNhbmciLCBNZXNzYWdlQm94QnV0dG9ucy5PSywgTWVzc2FnZUJveEljb24uV2FybmluZyk7DQogICAgICAgICAgICByZXR1cm47DQogICAgICAgIH0NCg0KICAgICAgICBQcm9jZXNzU3RhcnRJbmZvIHN0YXJ0SW5mbyA9IG5ldyBQcm9jZXNzU3RhcnRJbmZvKCk7DQogICAgICAgIHN0YXJ0SW5mby5GaWxlTmFtZSA9IHJwY3MzUGF0aDsNCiAgICAgICAgc3RhcnRJbmZvLkFyZ3VtZW50cyA9IHN0cmluZy5Gb3JtYXQoIlwiezB9XCIgLS1uby1ndWkgLS1mdWxsc2NyZWVuIiwgdnNoUGF0aCk7DQogICAgICAgIHN0YXJ0SW5mby5Xb3JraW5nRGlyZWN0b3J5ID0gYmFzZURpcjsNCiAgICAgICAgc3RhcnRJbmZvLlVzZVNoZWxsRXhlY3V0ZSA9IGZhbHNlOw0KDQogICAgICAgIHRyeQ0KICAgICAgICB7DQogICAgICAgICAgICBQcm9jZXNzLlN0YXJ0KHN0YXJ0SW5mbyk7DQogICAgICAgIH0NCiAgICAgICAgY2F0Y2ggKEV4Y2VwdGlvbiBleCkNCiAgICAgICAgew0KICAgICAgICAgICAgTWVzc2FnZUJveC5TaG93KCJHYWdhbCBtZW5qYWxhbmthbiBYTUIgUlBDUzM6XG4iICsgZXguTWVzc2FnZSwgIkxhdW5jaGVyIEVycm9yIiwgTWVzc2FnZUJveEJ1dHRvbnMuT0ssIE1lc3NhZ2VCb3hJY29uLkVycm9yKTsNCiAgICAgICAgfQ0KICAgIH0NCn0=";

        public static string GetTemplateSource(string sourceTemplatePath, bool isXmbMode)
        {
            if (!string.IsNullOrWhiteSpace(sourceTemplatePath) && File.Exists(sourceTemplatePath))
            {
                return File.ReadAllText(sourceTemplatePath, Encoding.UTF8);
            }
            string b64 = isXmbMode ? EmbeddedXmbLauncherCsB64 : EmbeddedGameLauncherCsB64;
            return Encoding.UTF8.GetString(Convert.FromBase64String(b64));
        }

        public static TemplateCapabilities InspectTemplate(string sourceTemplatePath, bool isXmbMode)
        {
            string code = GetTemplateSource(sourceTemplatePath, isXmbMode);
            TemplateCapabilities caps = new TemplateCapabilities();
            caps.HasGamePath = GamePathRegex.IsMatch(code);
            caps.HasArgsLine = ArgsLineRegex.IsMatch(code);
            caps.HasGamepadQuit = code.Contains("COMBO_QUIT") && GamepadUsingHeaderRegex.IsMatch(code);
            return caps;
        }

        public static TemplateCapabilities InspectTemplate(string sourceTemplatePath)
        {
            bool isXmb = !string.IsNullOrWhiteSpace(sourceTemplatePath) &&
                (sourceTemplatePath.IndexOf("VSH", StringComparison.OrdinalIgnoreCase) >= 0 ||
                 sourceTemplatePath.IndexOf("XMB", StringComparison.OrdinalIgnoreCase) >= 0);
            return InspectTemplate(sourceTemplatePath, isXmb);
        }

        public static string ValidateGameInput(GameSourceMode mode, string rawInput)
        {
            if (string.IsNullOrWhiteSpace(rawInput))
            {
                if (mode == GameSourceMode.InstalledPkg) return "Title ID PKG (misal TITLEID01) tidak boleh kosong.";
                if (mode == GameSourceMode.CustomPath) return "Path relatif game tidak boleh kosong.";
                return "Nama folder game tidak boleh kosong.";
            }
            if (rawInput.Contains(".."))
            {
                return "Path/nama folder game tidak boleh mengandung '..'.";
            }
            char[] forbidden = mode == GameSourceMode.CustomPath
                ? new char[] { '<', '>', '"', '|', '?', '*' }
                : new char[] { '<', '>', ':', '"', '/', '|', '?', '*' };
            foreach (char c in rawInput)
            {
                if (Array.IndexOf(forbidden, c) >= 0 || c < 32)
                {
                    return string.Format("Input mengandung karakter terlarang Windows: '{0}'", c);
                }
            }
            return null;
        }

        public static string ValidateOutputFileName(string outputExeInput)
        {
            if (string.IsNullOrWhiteSpace(outputExeInput))
            {
                return "Nama file output launcher.exe tidak boleh kosong.";
            }
            string fileName = Path.GetFileName(outputExeInput.Trim().Trim('"'));
            if (string.IsNullOrWhiteSpace(fileName))
            {
                return "Nama file output launcher.exe tidak valid.";
            }
            char[] invalidNameChars = Path.GetInvalidFileNameChars();
            foreach (char c in fileName)
            {
                if (Array.IndexOf(invalidNameChars, c) >= 0)
                {
                    return string.Format("Nama file output mengandung karakter terlarang Windows: '{0}'", c);
                }
            }
            return null;
        }

        public static string SanitizeFileName(string name)
        {
            if (string.IsNullOrWhiteSpace(name)) return "";
            string s = name.Replace(":", " -").Trim();
            char[] invalid = Path.GetInvalidFileNameChars();
            StringBuilder sb = new StringBuilder(s.Length);
            foreach (char c in s)
            {
                if (Array.IndexOf(invalid, c) < 0) sb.Append(c);
            }
            return Regex.Replace(sb.ToString(), @"\s+", " ").Trim();
        }

        public static string BuildRelativeGamePath(GameSourceMode mode, string input)
        {
            string clean = (input ?? "").Trim().Trim('"').Replace('/', '\\').Trim('\\');
            if (mode == GameSourceMode.DiscFolder)
            {
                return @"games\" + clean + @"\PS3_GAME\USRDIR\EBOOT.BIN";
            }
            if (mode == GameSourceMode.InstalledPkg)
            {
                return @"dev_hdd0\game\" + clean + @"\USRDIR\EBOOT.BIN";
            }
            return clean;
        }

        public static bool TryDetectModeFromPath(string rawInput, string rootDir, out GameSourceMode mode, out string extracted)
        {
            mode = GameSourceMode.DiscFolder;
            extracted = "";
            if (string.IsNullOrWhiteSpace(rawInput)) return false;

            string s = rawInput.Trim().Trim('"').Replace('/', '\\');

            int pkgIdx = s.IndexOf(@"\dev_hdd0\game\", StringComparison.OrdinalIgnoreCase);
            if (pkgIdx >= 0 || s.StartsWith(@"dev_hdd0\game\", StringComparison.OrdinalIgnoreCase))
            {
                mode = GameSourceMode.InstalledPkg;
                string sub = pkgIdx >= 0 ? s.Substring(pkgIdx + 15) : s.Substring(14);
                int slash = sub.IndexOf('\\');
                extracted = (slash >= 0 ? sub.Substring(0, slash) : sub).Trim('\\', ' ');
                return !string.IsNullOrEmpty(extracted);
            }

            int gamesIdx = s.IndexOf(@"\games\", StringComparison.OrdinalIgnoreCase);
            if (gamesIdx >= 0 || s.StartsWith(@"games\", StringComparison.OrdinalIgnoreCase))
            {
                mode = GameSourceMode.DiscFolder;
                extracted = ExtractGameFolderInput(s);
                return !string.IsNullOrEmpty(extracted);
            }

            if (File.Exists(s))
            {
                mode = GameSourceMode.CustomPath;
                string normRoot = (rootDir ?? "").TrimEnd('\\') + "\\";
                if (!string.IsNullOrEmpty(rootDir) && s.StartsWith(normRoot, StringComparison.OrdinalIgnoreCase))
                {
                    extracted = s.Substring(normRoot.Length);
                }
                else
                {
                    extracted = s;
                }
                return true;
            }

            return false;
        }

        public static string ExtractGameFolderInput(string rawInput)
        {
            if (string.IsNullOrWhiteSpace(rawInput)) return "";
            string s = rawInput.Trim().Trim('"').Replace('/', '\\');

            int pkgIdx = s.IndexOf(@"\dev_hdd0\game\", StringComparison.OrdinalIgnoreCase);
            if (pkgIdx >= 0) s = s.Substring(pkgIdx + 14);
            else if (s.StartsWith(@"dev_hdd0\game\", StringComparison.OrdinalIgnoreCase)) s = s.Substring(14);

            int gamesIdx = s.IndexOf(@"\games\", StringComparison.OrdinalIgnoreCase);
            if (gamesIdx >= 0)
            {
                s = s.Substring(gamesIdx + 7);
            }
            else if (s.StartsWith(@"games\", StringComparison.OrdinalIgnoreCase))
            {
                s = s.Substring(6);
            }

            string suffix = @"\PS3_GAME\USRDIR\EBOOT.BIN";
            int suffixIdx = s.IndexOf(suffix, StringComparison.OrdinalIgnoreCase);
            if (suffixIdx >= 0)
            {
                s = s.Substring(0, suffixIdx);
            }
            else
            {
                int ps3GameIdx = s.IndexOf(@"\PS3_GAME", StringComparison.OrdinalIgnoreCase);
                if (ps3GameIdx >= 0)
                {
                    s = s.Substring(0, ps3GameIdx);
                }
                else
                {
                    int usrdirIdx = s.IndexOf(@"\USRDIR", StringComparison.OrdinalIgnoreCase);
                    if (usrdirIdx >= 0) s = s.Substring(0, usrdirIdx);
                }
            }

            return s.Trim('\\', ' ');
        }

        private static string EscapeCSharpString(string value)
        {
            if (value == null) return "";
            return value
                .Replace("\\", "\\\\")
                .Replace("\"", "\\\"")
                .Replace("\r", "")
                .Replace("\n", " ");
        }

        private static string RemoveGamepadUsingBlock(string code)
        {
            Match m = GamepadUsingHeaderRegex.Match(code);
            if (!m.Success) return code;

            int braceStart = code.IndexOf('{', m.Index + m.Length);
            if (braceStart < 0) return code;

            int depth = 0;
            int braceEnd = -1;
            for (int i = braceStart; i < code.Length; i++)
            {
                if (code[i] == '{') depth++;
                else if (code[i] == '}')
                {
                    depth--;
                    if (depth == 0)
                    {
                        braceEnd = i;
                        break;
                    }
                }
            }
            if (braceEnd < 0) return code;

            return code.Substring(0, m.Index) + "Process.Start(startInfo);" + code.Substring(braceEnd + 1);
        }

        public static string BuildPatchedSource(
            string sourceTemplatePath,
            bool isXmbMode,
            string relativeGamePath,
            bool optNoGui,
            bool optFullscreen,
            bool optGamepadQuit,
            string fileDescription,
            string fileVersion,
            string productName,
            string productVersion,
            string copyright,
            string companyName,
            string comments)
        {
            string code = GetTemplateSource(sourceTemplatePath, isXmbMode);

            // 1. Replace gamePath if template uses Path.Combine(baseDir, "...")
            if (GamePathRegex.IsMatch(code) && !string.IsNullOrWhiteSpace(relativeGamePath))
            {
                string safeVerbatim = relativeGamePath.Replace("\"", "");
                code = GamePathRegex.Replace(code, "${1}@\"" + safeVerbatim + "\"${2}", 1);
            }

            // 2. Patch RPCS3 Arguments (--no-gui / --fullscreen)
            string flags = (optNoGui ? " --no-gui" : "") + (optFullscreen ? " --fullscreen" : "");
            code = ArgsLineRegex.Replace(
                code,
                m => string.Format("startInfo.Arguments = string.Format(\"\\\"{{0}}\\\"{0}\", {1});", flags, m.Groups[1].Value),
                1);

            // 3. Patch Gamepad Select+Start quit loop if unchecked
            if (!optGamepadQuit && GamepadUsingHeaderRegex.IsMatch(code))
            {
                code = RemoveGamepadUsingBlock(code);
            }

            // 4. Inject Assembly Attributes
            code = Regex.Replace(code, @"^\s*\[assembly:\s*[^\]]+\]\s*\r?\n?", "", RegexOptions.Multiline);

            string normFileVer = VersionResourceHelper.NormalizeFourPartVersion(fileVersion);
            StringBuilder attrs = new StringBuilder();
            attrs.AppendLine("// Auto-generated Windows Assembly Properties");
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyTitle(\"{0}\")]\r\n", EscapeCSharpString(fileDescription));
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyDescription(\"{0}\")]\r\n", EscapeCSharpString(comments));
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyCompany(\"{0}\")]\r\n", EscapeCSharpString(companyName));
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyProduct(\"{0}\")]\r\n", EscapeCSharpString(productName));
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyCopyright(\"{0}\")]\r\n", EscapeCSharpString(copyright));
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyVersion(\"{0}\")]\r\n", normFileVer);
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyFileVersion(\"{0}\")]\r\n", normFileVer);
            attrs.AppendFormat("[assembly: System.Reflection.AssemblyInformationalVersion(\"{0}\")]\r\n", EscapeCSharpString(string.IsNullOrWhiteSpace(productVersion) ? normFileVer : productVersion.Trim()));
            attrs.AppendLine();

            MatchCollection usingMatches = Regex.Matches(code, @"^\s*using\s+(?:[A-Za-z_][A-Za-z0-9_]*\s*=\s*)?[A-Za-z_][A-Za-z0-9_.]*\s*;\s*\r?\n?", RegexOptions.Multiline);
            if (usingMatches.Count > 0)
            {
                Match last = usingMatches[usingMatches.Count - 1];
                int insertPos = last.Index + last.Length;
                code = code.Insert(insertPos, "\r\n" + attrs.ToString());
            }
            else
            {
                code = attrs.ToString() + code;
            }

            return code;
        }
    }

    public class LauncherCompilerForm : Form
    {
        private readonly string _rootDir;
        private Label lblSourceMode;
        private RadioButton rdoModeDisc;
        private RadioButton rdoModePkg;
        private RadioButton rdoModeCustom;
        private Label lblFolderLabel;
        private ComboBox cmbGameFolder;
        private Label lblPrefix;
        private Label lblSuffix;
        private Button btnBrowseGame;
        private Button btnSyncName;
        private Label lblGamePathPreview;
        private Label lblGameExistsStatus;
        private TextBox txtOutputExe;

        private CheckBox chkXmbMode;
        private CheckBox chkFullscreen;
        private CheckBox chkNoGui;
        private CheckBox chkGamepadQuit;

        private TextBox txtIconSource;
        private Button btnUseIcon0;
        private PictureBox picIconPreview;
        private Label lblIconInfo;
        private CheckBox chkMultiRes;
        private CheckBox chkSaveIcoSideBySide;
        private CheckBox chkAutoIcon0;

        private TextBox txtFileDesc;
        private TextBox txtFileType;
        private TextBox txtFileVersion;
        private TextBox txtProductName;
        private TextBox txtProductVersion;
        private TextBox txtCopyright;
        private ComboBox cmbLanguage;
        private TextBox txtCompany;
        private TextBox txtComments;

        private Label lblStatus;
        private Button btnResetPreset;
        private Button btnCompile;
        private Button btnOpenFolder;

        private string _lastCompiledExe;
        private bool _isCompiling;
        private bool _suppressModeEvents;
        private TemplateCapabilities _templateCaps = new TemplateCapabilities();
        private GameSourceMode _sourceMode = GameSourceMode.DiscFolder;

        public LauncherCompilerForm(string rootDir)
        {
            _rootDir = string.IsNullOrWhiteSpace(rootDir) ? AppDomain.CurrentDomain.BaseDirectory : rootDir.TrimEnd('\\');
            InitializeUI();
            LoadDefaultsAndPresets();
            WireDragAndDrop();
        }

        private void InitializeUI()
        {
            this.Text = "PS3 Launcher Compiler (Windows GUI)";
            this.Font = new Font("Segoe UI", 9F, FontStyle.Regular);
            this.FormBorderStyle = FormBorderStyle.FixedDialog;
            this.MaximizeBox = false;
            this.StartPosition = FormStartPosition.CenterScreen;
            this.BackColor = Color.FromArgb(245, 247, 250);
            this.ClientSize = new Size(824, 736);

            int pad = 14;
            int fullW = this.ClientSize.Width - (pad * 2);

            // Header Banner
            Panel pnlHeader = new Panel();
            pnlHeader.BackColor = Color.FromArgb(24, 34, 54);
            pnlHeader.Dock = DockStyle.Top;
            pnlHeader.Height = 58;

            Label lblTitle = new Label();
            lblTitle.UseMnemonic = false;
            lblTitle.Text = "RPCS3 PS3 Launcher Compiler";
            lblTitle.Font = new Font("Segoe UI", 12.5F, FontStyle.Bold);
            lblTitle.ForeColor = Color.White;
            lblTitle.AutoSize = true;
            lblTitle.Location = new Point(16, 8);

            Label lblSub = new Label();
            lblSub.UseMnemonic = false;
            lblSub.Text = "Buat Launcher Game PS3 (Disc / PKG) atau Launcher XMB (.exe) dengan ikon multi-resolusi";
            lblSub.Font = new Font("Segoe UI", 8.5F, FontStyle.Regular);
            lblSub.ForeColor = Color.FromArgb(185, 200, 225);
            lblSub.AutoSize = true;
            lblSub.Location = new Point(17, 34);

            pnlHeader.Controls.Add(lblTitle);
            pnlHeader.Controls.Add(lblSub);
            this.Controls.Add(pnlHeader);

            int y = 70;

            // --- GROUP 1: Target Game, Opsi RPCS3 & Output ---
            GroupBox grpGame = new GroupBox();
            grpGame.Text = " 1. Path Game, Opsi RPCS3 && Output Launcher ";
            grpGame.Font = new Font("Segoe UI", 9F, FontStyle.Bold);
            grpGame.Location = new Point(pad, y);
            grpGame.Size = new Size(fullW, 210);
            this.Controls.Add(grpGame);

            int gy = 24;
            lblSourceMode = new Label();
            lblSourceMode.UseMnemonic = false;
            lblSourceMode.Text = "Sumber Game:";
            lblSourceMode.Font = new Font("Segoe UI", 9F, FontStyle.Regular);
            lblSourceMode.Location = new Point(14, gy + 2);
            lblSourceMode.Size = new Size(118, 20);
            grpGame.Controls.Add(lblSourceMode);

            rdoModeDisc = new RadioButton();
            rdoModeDisc.Text = @"Folder Disc (games\)";
            rdoModeDisc.Font = new Font("Segoe UI", 8.8F);
            rdoModeDisc.Checked = true;
            rdoModeDisc.AutoSize = true;
            rdoModeDisc.Location = new Point(136, gy + 1);
            rdoModeDisc.CheckedChanged += delegate { if (rdoModeDisc.Checked) SwitchSourceMode(GameSourceMode.DiscFolder); };
            grpGame.Controls.Add(rdoModeDisc);

            rdoModePkg = new RadioButton();
            rdoModePkg.Text = @"Installed PKG (dev_hdd0\game\)";
            rdoModePkg.Font = new Font("Segoe UI", 8.8F);
            rdoModePkg.AutoSize = true;
            rdoModePkg.Location = new Point(296, gy + 1);
            rdoModePkg.CheckedChanged += delegate { if (rdoModePkg.Checked) SwitchSourceMode(GameSourceMode.InstalledPkg); };
            grpGame.Controls.Add(rdoModePkg);

            rdoModeCustom = new RadioButton();
            rdoModeCustom.Text = "Path Relatif Kustom";
            rdoModeCustom.Font = new Font("Segoe UI", 8.8F);
            rdoModeCustom.AutoSize = true;
            rdoModeCustom.Location = new Point(526, gy + 1);
            rdoModeCustom.CheckedChanged += delegate { if (rdoModeCustom.Checked) SwitchSourceMode(GameSourceMode.CustomPath); };
            grpGame.Controls.Add(rdoModeCustom);

            gy += 30;
            lblFolderLabel = new Label();
            lblFolderLabel.UseMnemonic = false;
            lblFolderLabel.Text = "Folder Game:";
            lblFolderLabel.Font = new Font("Segoe UI", 9F, FontStyle.Regular);
            lblFolderLabel.Location = new Point(14, gy + 3);
            lblFolderLabel.Size = new Size(118, 20);
            grpGame.Controls.Add(lblFolderLabel);

            lblPrefix = new Label();
            lblPrefix.UseMnemonic = false;
            lblPrefix.Text = @"games\";
            lblPrefix.Font = new Font("Consolas", 9F, FontStyle.Bold);
            lblPrefix.ForeColor = Color.FromArgb(55, 65, 81);
            lblPrefix.AutoSize = true;
            lblPrefix.Location = new Point(136, gy + 4);
            grpGame.Controls.Add(lblPrefix);

            cmbGameFolder = new ComboBox();
            cmbGameFolder.Font = new Font("Segoe UI", 9F);
            cmbGameFolder.Location = new Point(188, gy);
            cmbGameFolder.Size = new Size(274, 24);
            cmbGameFolder.TextChanged += delegate { OnGameFolderChanged(); };
            grpGame.Controls.Add(cmbGameFolder);

            lblSuffix = new Label();
            lblSuffix.UseMnemonic = false;
            lblSuffix.Text = @"\PS3_GAME\USRDIR\EBOOT.BIN";
            lblSuffix.Font = new Font("Consolas", 8.5F, FontStyle.Regular);
            lblSuffix.ForeColor = Color.FromArgb(75, 85, 99);
            lblSuffix.AutoSize = true;
            lblSuffix.Location = new Point(466, gy + 5);
            grpGame.Controls.Add(lblSuffix);

            btnBrowseGame = CreateFlatButton("Browse...", 700, gy - 1, 82, 26);
            btnBrowseGame.Click += delegate { BrowseGameFolder(); };
            grpGame.Controls.Add(btnBrowseGame);

            gy += 27;
            lblGamePathPreview = new Label();
            lblGamePathPreview.UseMnemonic = false;
            lblGamePathPreview.Font = new Font("Consolas", 8.2F, FontStyle.Regular);
            lblGamePathPreview.ForeColor = Color.FromArgb(30, 64, 175);
            lblGamePathPreview.Location = new Point(136, gy);
            lblGamePathPreview.Size = new Size(646, 18);
            grpGame.Controls.Add(lblGamePathPreview);

            gy += 18;
            lblGameExistsStatus = new Label();
            lblGameExistsStatus.UseMnemonic = false;
            lblGameExistsStatus.Font = new Font("Segoe UI", 8F, FontStyle.Italic);
            lblGameExistsStatus.Location = new Point(136, gy);
            lblGameExistsStatus.Size = new Size(646, 18);
            grpGame.Controls.Add(lblGameExistsStatus);

            gy += 24;
            AddLabel(grpGame, "Output Launcher:", 14, gy + 3, 118);
            txtOutputExe = new TextBox();
            txtOutputExe.Font = new Font("Segoe UI", 9F);
            txtOutputExe.Location = new Point(136, gy);
            txtOutputExe.Size = new Size(450, 24);
            grpGame.Controls.Add(txtOutputExe);

            btnSyncName = CreateFlatButton("= Nama Game", 592, gy - 1, 102, 26);
            btnSyncName.Font = new Font("Segoe UI", 8.2F);
            btnSyncName.Click += delegate { SyncOutputNameFromGame(); };
            grpGame.Controls.Add(btnSyncName);

            Button btnBrowseOut = CreateFlatButton("Browse...", 700, gy - 1, 82, 26);
            btnBrowseOut.Click += delegate { BrowseOutputExe(); };
            grpGame.Controls.Add(btnBrowseOut);

            gy += 34;
            AddLabel(grpGame, "Opsi RPCS3:", 14, gy + 2, 118);
            chkXmbMode = new CheckBox();
            chkXmbMode.Text = "Launcher XMB";
            chkXmbMode.Font = new Font("Segoe UI", 8.8F);
            chkXmbMode.Checked = false;
            chkXmbMode.AutoSize = true;
            chkXmbMode.Location = new Point(136, gy + 1);
            chkXmbMode.CheckedChanged += delegate { OnXmbModeChanged(); };
            grpGame.Controls.Add(chkXmbMode);

            chkFullscreen = new CheckBox();
            chkFullscreen.Text = "Fullscreen (--fullscreen)";
            chkFullscreen.Font = new Font("Segoe UI", 8.8F);
            chkFullscreen.Checked = true;
            chkFullscreen.AutoSize = true;
            chkFullscreen.Location = new Point(256, gy + 1);
            grpGame.Controls.Add(chkFullscreen);

            chkNoGui = new CheckBox();
            chkNoGui.Text = "Tanpa GUI (--no-gui)";
            chkNoGui.Font = new Font("Segoe UI", 8.8F);
            chkNoGui.Checked = true;
            chkNoGui.AutoSize = true;
            chkNoGui.Location = new Point(422, gy + 1);
            grpGame.Controls.Add(chkNoGui);

            chkGamepadQuit = new CheckBox();
            chkGamepadQuit.Text = "Keluar via Stik (Select + Start)";
            chkGamepadQuit.Font = new Font("Segoe UI", 8.8F);
            chkGamepadQuit.Checked = true;
            chkGamepadQuit.AutoSize = true;
            chkGamepadQuit.Location = new Point(574, gy + 1);
            grpGame.Controls.Add(chkGamepadQuit);

            y += grpGame.Height + 10;

            // --- GROUP 2: Icon Launcher Multi-Resolusi ---
            GroupBox grpIcon = new GroupBox();
            grpIcon.Text = " 2. Icon Launcher Multi-Resolusi (Hybrid BMP+PNG) ";
            grpIcon.Font = new Font("Segoe UI", 9F, FontStyle.Bold);
            grpIcon.Location = new Point(pad, y);
            grpIcon.Size = new Size(fullW, 140);
            this.Controls.Add(grpIcon);

            Panel pnlPreviewFrame = new Panel();
            pnlPreviewFrame.BackColor = Color.White;
            pnlPreviewFrame.BorderStyle = BorderStyle.FixedSingle;
            pnlPreviewFrame.Location = new Point(14, 24);
            pnlPreviewFrame.Size = new Size(92, 92);
            grpIcon.Controls.Add(pnlPreviewFrame);

            picIconPreview = new PictureBox();
            picIconPreview.Dock = DockStyle.Fill;
            picIconPreview.SizeMode = PictureBoxSizeMode.Zoom;
            pnlPreviewFrame.Controls.Add(picIconPreview);

            AddLabel(grpIcon, "File Gambar / Ikon:", 120, 27, 118);
            txtIconSource = new TextBox();
            txtIconSource.Font = new Font("Segoe UI", 9F);
            txtIconSource.Location = new Point(242, 24);
            txtIconSource.Size = new Size(294, 24);
            txtIconSource.TextChanged += delegate { UpdateIconPreview(); };
            grpIcon.Controls.Add(txtIconSource);

            Button btnResetIcon = CreateFlatButton("icon.png", 542, 23, 72, 26);
            btnResetIcon.Font = new Font("Segoe UI", 8.2F);
            btnResetIcon.Click += delegate { ResetToRootIconPng(); };
            grpIcon.Controls.Add(btnResetIcon);

            btnUseIcon0 = CreateFlatButton("ICON0", 618, 23, 76, 26);
            btnUseIcon0.Font = new Font("Segoe UI", 8.2F);
            btnUseIcon0.Enabled = false;
            btnUseIcon0.Click += delegate { UseGameIcon0(); };
            grpIcon.Controls.Add(btnUseIcon0);

            Button btnBrowseIcon = CreateFlatButton("Browse...", 700, 23, 82, 26);
            btnBrowseIcon.Click += delegate { BrowseIconSource(); };
            grpIcon.Controls.Add(btnBrowseIcon);

            chkMultiRes = new CheckBox();
            chkMultiRes.Text = "Konversi otomatis ke ICO multi-resolusi (16-48 px DIB + 64-256 px PNG)";
            chkMultiRes.Font = new Font("Segoe UI", 8.8F);
            chkMultiRes.Checked = true;
            chkMultiRes.AutoSize = true;
            chkMultiRes.Location = new Point(120, 54);
            grpIcon.Controls.Add(chkMultiRes);

            chkAutoIcon0 = new CheckBox();
            chkAutoIcon0.Text = "Pakai ICON0.PNG dari folder game secara otomatis jika tersedia";
            chkAutoIcon0.Font = new Font("Segoe UI", 8.5F);
            chkAutoIcon0.Checked = false;
            chkAutoIcon0.AutoSize = true;
            chkAutoIcon0.Location = new Point(120, 75);
            chkAutoIcon0.CheckedChanged += delegate { if (chkAutoIcon0.Checked) TryAutoApplyIcon0(); };
            grpIcon.Controls.Add(chkAutoIcon0);

            chkSaveIcoSideBySide = new CheckBox();
            chkSaveIcoSideBySide.Text = "Simpan juga file .ico hasil konversi di folder output";
            chkSaveIcoSideBySide.Font = new Font("Segoe UI", 8.5F);
            chkSaveIcoSideBySide.Checked = false;
            chkSaveIcoSideBySide.AutoSize = true;
            chkSaveIcoSideBySide.Location = new Point(120, 96);
            grpIcon.Controls.Add(chkSaveIcoSideBySide);

            lblIconInfo = new Label();
            lblIconInfo.UseMnemonic = false;
            lblIconInfo.Font = new Font("Segoe UI", 8F, FontStyle.Italic);
            lblIconInfo.ForeColor = Color.FromArgb(75, 85, 99);
            lblIconInfo.Location = new Point(120, 117);
            lblIconInfo.Size = new Size(642, 18);
            grpIcon.Controls.Add(lblIconInfo);

            y += grpIcon.Height + 10;

            // --- GROUP 3: Rincian Properti Program Windows ---
            GroupBox grpProps = new GroupBox();
            grpProps.Text = " 3. Rincian Properti Program Windows (Tab Details) ";
            grpProps.Font = new Font("Segoe UI", 9F, FontStyle.Bold);
            grpProps.Location = new Point(pad, y);
            grpProps.Size = new Size(fullW, 206);
            this.Controls.Add(grpProps);

            int py = 25;
            int col1LblX = 14, col1TxtX = 136, col1W = 246;
            int col2LblX = 402, col2TxtX = 530, col2W = 252;

            AddLabel(grpProps, "Keterangan File:", col1LblX, py + 3, 118);
            txtFileDesc = AddTextBox(grpProps, col1TxtX, py, col1W);

            AddLabel(grpProps, "Jenis (Otomatis):", col2LblX, py + 3, 124);
            txtFileType = AddTextBox(grpProps, col2TxtX, py, col2W);
            txtFileType.Text = "Aplikasi (.exe) [VFT_APP]";
            txtFileType.ReadOnly = true;
            txtFileType.BackColor = Color.FromArgb(236, 239, 244);

            py += 33;
            AddLabel(grpProps, "Versi File:", col1LblX, py + 3, 118);
            txtFileVersion = AddTextBox(grpProps, col1TxtX, py, col1W);

            AddLabel(grpProps, "Product Version:", col2LblX, py + 3, 124);
            txtProductVersion = AddTextBox(grpProps, col2TxtX, py, col2W);

            py += 33;
            AddLabel(grpProps, "Product Name:", col1LblX, py + 3, 118);
            txtProductName = AddTextBox(grpProps, col1TxtX, py, col1W);

            AddLabel(grpProps, "Bahasa (Language):", col2LblX, py + 3, 124);
            cmbLanguage = new ComboBox();
            cmbLanguage.Font = new Font("Segoe UI", 9F);
            cmbLanguage.DropDownStyle = ComboBoxStyle.DropDownList;
            cmbLanguage.Location = new Point(col2TxtX, py);
            cmbLanguage.Size = new Size(col2W, 24);
            cmbLanguage.Items.Add(new LangItem("Indonesia (0x0421)", 0x0421));
            cmbLanguage.Items.Add(new LangItem("English - United States (0x0409)", 0x0409));
            cmbLanguage.Items.Add(new LangItem("Bahasa Netral (0x0000)", 0x0000));
            cmbLanguage.Items.Add(new LangItem("English - United Kingdom (0x0809)", 0x0809));
            cmbLanguage.Items.Add(new LangItem("Japanese - Japan (0x0411)", 0x0411));
            cmbLanguage.Items.Add(new LangItem("Chinese - Simplified (0x0804)", 0x0804));
            cmbLanguage.Items.Add(new LangItem("Korean - Korea (0x0412)", 0x0412));
            cmbLanguage.SelectedIndex = 0;
            grpProps.Controls.Add(cmbLanguage);

            py += 33;
            AddLabel(grpProps, "Hak Cipta:", col1LblX, py + 3, 118);
            txtCopyright = AddTextBox(grpProps, col1TxtX, py, col1W);

            AddLabel(grpProps, "Perusahaan (Ops.):", col2LblX, py + 3, 124);
            txtCompany = AddTextBox(grpProps, col2TxtX, py, col2W);

            py += 33;
            AddLabel(grpProps, "Komentar (Ops.):", col1LblX, py + 3, 118);
            txtComments = AddTextBox(grpProps, col1TxtX, py, 646);

            y += grpProps.Height + 12;

            // --- Bottom Bar: Status & Action Buttons ---
            lblStatus = new Label();
            lblStatus.UseMnemonic = false;
            lblStatus.Text = "Siap (drag & drop gambar, folder game, atau EBOOT.BIN ke jendela ini).";
            lblStatus.Font = new Font("Segoe UI", 8.8F, FontStyle.Regular);
            lblStatus.ForeColor = Color.FromArgb(55, 65, 81);
            lblStatus.Location = new Point(pad, y + 8);
            lblStatus.Size = new Size(360, 24);
            this.Controls.Add(lblStatus);

            btnResetPreset = CreateFlatButton("Reset Preset", 380, y, 96, 34);
            btnResetPreset.Click += delegate { ResetToFactoryDefaults(); };
            this.Controls.Add(btnResetPreset);

            btnOpenFolder = CreateFlatButton("Buka Lokasi EXE", 484, y, 124, 34);
            btnOpenFolder.Enabled = false;
            btnOpenFolder.Click += delegate { OpenOutputLocation(); };
            this.Controls.Add(btnOpenFolder);

            btnCompile = new Button();
            btnCompile.Text = "Kompilasi Launcher (.exe)";
            btnCompile.Font = new Font("Segoe UI", 9.5F, FontStyle.Bold);
            btnCompile.BackColor = Color.FromArgb(37, 99, 235);
            btnCompile.ForeColor = Color.White;
            btnCompile.FlatStyle = FlatStyle.Flat;
            btnCompile.FlatAppearance.BorderSize = 0;
            btnCompile.Cursor = Cursors.Hand;
            btnCompile.Location = new Point(616, y);
            btnCompile.Size = new Size(194, 34);
            btnCompile.Click += delegate { StartCompileAsync(); };
            this.Controls.Add(btnCompile);

            this.FormClosing += delegate { SaveCurrentPresets(); };
        }

        private void AddLabel(Control parent, string text, int x, int y, int width)
        {
            Label lbl = new Label();
            lbl.UseMnemonic = false;
            lbl.Text = text;
            lbl.Font = new Font("Segoe UI", 9F, FontStyle.Regular);
            lbl.Location = new Point(x, y);
            lbl.Size = new Size(width, 20);
            parent.Controls.Add(lbl);
        }

        private TextBox AddTextBox(Control parent, int x, int y, int width)
        {
            TextBox tb = new TextBox();
            tb.Font = new Font("Segoe UI", 9F);
            tb.Location = new Point(x, y);
            tb.Size = new Size(width, 24);
            parent.Controls.Add(tb);
            return tb;
        }

        private Button CreateFlatButton(string text, int x, int y, int w, int h)
        {
            Button btn = new Button();
            btn.Text = text;
            btn.Font = new Font("Segoe UI", 8.5F, FontStyle.Regular);
            btn.BackColor = Color.White;
            btn.FlatStyle = FlatStyle.Flat;
            btn.FlatAppearance.BorderColor = Color.FromArgb(203, 213, 225);
            btn.Cursor = Cursors.Hand;
            btn.Location = new Point(x, y);
            btn.Size = new Size(w, h);
            return btn;
        }

        private void WireDragAndDrop()
        {
            this.AllowDrop = true;
            this.DragEnter += (s, e) =>
            {
                if (e.Data.GetDataPresent(DataFormats.FileDrop))
                {
                    e.Effect = DragDropEffects.Copy;
                }
            };
            this.DragDrop += (s, e) =>
            {
                string[] files = e.Data.GetData(DataFormats.FileDrop) as string[];
                if (files == null || files.Length == 0) return;
                string dropped = files[0];

                if (Directory.Exists(dropped))
                {
                    GameSourceMode detectedMode;
                    string extracted;
                    if (LauncherCompilerCore.TryDetectModeFromPath(dropped, _rootDir, out detectedMode, out extracted))
                    {
                        SetModeAndInput(detectedMode, extracted);
                        lblStatus.Text = "Folder game dimuat via drag-and-drop: " + extracted;
                        lblStatus.ForeColor = Color.FromArgb(37, 99, 235);
                    }
                    else
                    {
                        string folder = Path.GetFileName(dropped.TrimEnd('\\'));
                        if (Directory.Exists(Path.Combine(dropped, @"USRDIR")) && !Directory.Exists(Path.Combine(dropped, @"PS3_GAME")))
                        {
                            SetModeAndInput(GameSourceMode.InstalledPkg, folder);
                        }
                        else
                        {
                            cmbGameFolder.Text = folder;
                        }
                        lblStatus.Text = "Folder dimuat via drag-and-drop: " + folder;
                        lblStatus.ForeColor = Color.FromArgb(37, 99, 235);
                    }
                }
                else if (File.Exists(dropped))
                {
                    string ext = (Path.GetExtension(dropped) ?? "").ToLowerInvariant();
                    string fn = Path.GetFileName(dropped);
                    if (ext == ".png" || ext == ".ico" || ext == ".jpg" || ext == ".jpeg" || ext == ".bmp")
                    {
                        txtIconSource.Text = dropped;
                        lblStatus.Text = "Gambar ikon dimuat: " + fn;
                        lblStatus.ForeColor = Color.FromArgb(37, 99, 235);
                    }
                    else if (ext == ".bin" || ext == ".self")
                    {
                        GameSourceMode detectedMode;
                        string extracted;
                        if (LauncherCompilerCore.TryDetectModeFromPath(dropped, _rootDir, out detectedMode, out extracted))
                        {
                            if (chkXmbMode.Checked) chkXmbMode.Checked = false;
                            SetModeAndInput(detectedMode, extracted);
                            lblStatus.Text = "Target game dimuat via drag-and-drop: " + fn;
                            lblStatus.ForeColor = Color.FromArgb(37, 99, 235);
                        }
                    }
                }
            };
        }

        private void LoadDefaultsAndPresets()
        {
            txtOutputExe.Text = "MyAppLauncher.exe";
            ResetToRootIconPng();

            try
            {
                string rootPng = Path.Combine(_rootDir, "icon.png");
                if (File.Exists(rootPng))
                {
                    using (Bitmap bmp = new Bitmap(rootPng))
                    {
                        IntPtr hIcon = bmp.GetHicon();
                        this.Icon = (Icon)Icon.FromHandle(hIcon).Clone();
                        NativeMethods.DestroyIcon(hIcon);
                    }
                }
            }
            catch { }

            ApplyDefaultPropertyFields();
            ApplySavedPresets();
            UpdateSourceModeUI(true);
            OnXmbModeChanged();
        }

        private void ApplyDefaultPropertyFields()
        {
            txtFileDesc.Text = "MyApp PS3 Launcher";
            txtFileVersion.Text = "1.0.0.0";
            txtProductVersion.Text = "1.0.0.0";
            txtProductName.Text = "RPCS3 PlayStation 3 Launcher";
            txtCopyright.Text = "Copyright \u00A9 2026";
            txtCompany.Text = "Custom PS3 Launcher";
            txtComments.Text = "Standalone PS3 Game Launcher for RPCS3";
            cmbLanguage.SelectedIndex = 0;
            chkMultiRes.Checked = true;
            chkSaveIcoSideBySide.Checked = false;
            chkAutoIcon0.Checked = false;
            chkXmbMode.Checked = false;
            chkFullscreen.Checked = true;
            chkNoGui.Checked = true;
            chkGamepadQuit.Checked = true;
        }

        private void ApplySavedPresets()
        {
            var cfg = PresetConfig.Load();
            if (cfg.Count == 0) return;

            string val;
            if (cfg.TryGetValue("FileDesc", out val) && !string.IsNullOrWhiteSpace(val)) txtFileDesc.Text = val;
            if (cfg.TryGetValue("FileVersion", out val) && !string.IsNullOrWhiteSpace(val)) txtFileVersion.Text = val;
            if (cfg.TryGetValue("ProductVersion", out val) && !string.IsNullOrWhiteSpace(val)) txtProductVersion.Text = val;
            if (cfg.TryGetValue("ProductName", out val) && !string.IsNullOrWhiteSpace(val)) txtProductName.Text = val;
            if (cfg.TryGetValue("Copyright", out val)) txtCopyright.Text = val;
            if (cfg.TryGetValue("Company", out val)) txtCompany.Text = val;
            if (cfg.TryGetValue("Comments", out val)) txtComments.Text = val;

            ushort savedLang;
            if (cfg.TryGetValue("LanguageId", out val) && ushort.TryParse(val, out savedLang))
            {
                for (int i = 0; i < cmbLanguage.Items.Count; i++)
                {
                    LangItem li = cmbLanguage.Items[i] as LangItem;
                    if (li != null && li.LangId == savedLang)
                    {
                        cmbLanguage.SelectedIndex = i;
                        break;
                    }
                }
            }

            bool b;
            if (cfg.TryGetValue("MultiRes", out val) && bool.TryParse(val, out b)) chkMultiRes.Checked = b;
            if (cfg.TryGetValue("SaveIcoSideBySide", out val) && bool.TryParse(val, out b)) chkSaveIcoSideBySide.Checked = b;
            if (cfg.TryGetValue("AutoIcon0", out val) && bool.TryParse(val, out b)) chkAutoIcon0.Checked = b;
            if (cfg.TryGetValue("OptFullscreen", out val) && bool.TryParse(val, out b)) chkFullscreen.Checked = b;
            if (cfg.TryGetValue("OptNoGui", out val) && bool.TryParse(val, out b)) chkNoGui.Checked = b;
            if (cfg.TryGetValue("OptGamepadQuit", out val) && bool.TryParse(val, out b)) chkGamepadQuit.Checked = b;

            GameSourceMode savedMode;
            if (cfg.TryGetValue("GameSourceMode", out val) && Enum.TryParse(val, true, out savedMode))
            {
                _suppressModeEvents = true;
                _sourceMode = savedMode;
                rdoModeDisc.Checked = (savedMode == GameSourceMode.DiscFolder);
                rdoModePkg.Checked = (savedMode == GameSourceMode.InstalledPkg);
                rdoModeCustom.Checked = (savedMode == GameSourceMode.CustomPath);
                _suppressModeEvents = false;
            }
        }

        private void SaveCurrentPresets()
        {
            LangItem li = cmbLanguage.SelectedItem as LangItem;
            var dict = new Dictionary<string, string>
            {
                { "GameSourceMode", _sourceMode.ToString() },
                { "FileDesc", txtFileDesc.Text.Trim() },
                { "FileVersion", txtFileVersion.Text.Trim() },
                { "ProductVersion", txtProductVersion.Text.Trim() },
                { "ProductName", txtProductName.Text.Trim() },
                { "Copyright", txtCopyright.Text.Trim() },
                { "Company", txtCompany.Text.Trim() },
                { "Comments", txtComments.Text.Trim() },
                { "LanguageId", (li != null ? li.LangId : (ushort)0x0421).ToString() },
                { "MultiRes", chkMultiRes.Checked.ToString() },
                { "SaveIcoSideBySide", chkSaveIcoSideBySide.Checked.ToString() },
                { "AutoIcon0", chkAutoIcon0.Checked.ToString() },
                { "OptFullscreen", chkFullscreen.Checked.ToString() },
                { "OptNoGui", chkNoGui.Checked.ToString() },
                { "OptGamepadQuit", chkGamepadQuit.Checked.ToString() }
            };
            PresetConfig.Save(dict);
        }

        private void ResetToFactoryDefaults()
        {
            ApplyDefaultPropertyFields();
            ResetToRootIconPng();
            OnXmbModeChanged();
            SaveCurrentPresets();
            lblStatus.Text = "Preset dikembalikan ke pengaturan awal.";
            lblStatus.ForeColor = Color.FromArgb(37, 99, 235);
        }

        private string GetSelectedTemplatePath()
        {
            string fileName = chkXmbMode.Checked ? "Launcher_VSH-XMB.cs" : "Launcher.cs";
            return Path.Combine(_rootDir, fileName);
        }

        private void OnXmbModeChanged()
        {
            string sourceCs = GetSelectedTemplatePath();
            bool isXmb = chkXmbMode.Checked;
            _templateCaps = LauncherCompilerCore.InspectTemplate(sourceCs, isXmb);

            bool isGameMode = !chkXmbMode.Checked;
            lblSourceMode.Enabled = isGameMode;
            rdoModeDisc.Enabled = isGameMode;
            rdoModePkg.Enabled = isGameMode;
            rdoModeCustom.Enabled = isGameMode;
            lblFolderLabel.Enabled = isGameMode;
            cmbGameFolder.Enabled = isGameMode;
            btnBrowseGame.Enabled = isGameMode;
            btnSyncName.Enabled = isGameMode;
            lblPrefix.Enabled = isGameMode;
            lblSuffix.Enabled = isGameMode;
            chkAutoIcon0.Enabled = isGameMode;

            chkFullscreen.Enabled = _templateCaps.HasArgsLine;
            chkNoGui.Enabled = _templateCaps.HasArgsLine;
            chkGamepadQuit.Enabled = isGameMode && _templateCaps.HasGamepadQuit;

            if (!isGameMode)
            {
                btnUseIcon0.Enabled = false;
                string vshPath = Path.Combine(_rootDir, @"dev_flash\vsh\module\vsh.self");
                lblGamePathPreview.Text = @"Path di Launcher: dev_flash\vsh\module\vsh.self (Launcher XMB)";
                lblGamePathPreview.ForeColor = Color.FromArgb(124, 58, 237);

                if (File.Exists(vshPath))
                {
                    lblGameExistsStatus.Text = "[OK] Firmware PS3 (vsh.self) ditemukan di dev_flash.";
                    lblGameExistsStatus.ForeColor = Color.FromArgb(21, 128, 61);
                }
                else
                {
                    lblGameExistsStatus.Text = "[INFO] vsh.self belum ada di folder ini (kompilasi tetap dapat dilanjutkan).";
                    lblGameExistsStatus.ForeColor = Color.FromArgb(100, 116, 139);
                }

                if (string.Equals(txtOutputExe.Text.Trim(), "MyAppLauncher.exe", StringComparison.OrdinalIgnoreCase))
                {
                    txtOutputExe.Text = "MyXMBLauncher.exe";
                    txtFileDesc.Text = "PS3 XMB System Launcher";
                }
            }
            else
            {
                lblGamePathPreview.ForeColor = Color.FromArgb(30, 64, 175);
                if (string.Equals(txtOutputExe.Text.Trim(), "MyXMBLauncher.exe", StringComparison.OrdinalIgnoreCase))
                {
                    txtOutputExe.Text = "MyAppLauncher.exe";
                    txtFileDesc.Text = "MyApp PS3 Launcher";
                }
                OnGameFolderChanged();
            }
        }

        private void SetModeAndInput(GameSourceMode mode, string inputValue)
        {
            _suppressModeEvents = true;
            _sourceMode = mode;
            rdoModeDisc.Checked = (mode == GameSourceMode.DiscFolder);
            rdoModePkg.Checked = (mode == GameSourceMode.InstalledPkg);
            rdoModeCustom.Checked = (mode == GameSourceMode.CustomPath);
            _suppressModeEvents = false;

            UpdateSourceModeUI(false);
            cmbGameFolder.Text = inputValue ?? "";
            OnGameFolderChanged();
        }

        private void SwitchSourceMode(GameSourceMode mode)
        {
            if (_suppressModeEvents) return;
            _sourceMode = mode;
            UpdateSourceModeUI(true);
            OnGameFolderChanged();
        }

        private void UpdateSourceModeUI(bool populateDefaultValue)
        {
            int rowY = lblFolderLabel.Location.Y - 3;
            cmbGameFolder.Items.Clear();

            if (_sourceMode == GameSourceMode.DiscFolder)
            {
                lblFolderLabel.Text = "Folder Game:";
                lblPrefix.Text = @"games\";
                lblPrefix.Visible = true;
                lblSuffix.Text = @"\PS3_GAME\USRDIR\EBOOT.BIN";
                lblSuffix.Visible = true;

                cmbGameFolder.Location = new Point(188, rowY);
                cmbGameFolder.Size = new Size(274, 24);
                lblSuffix.Location = new Point(466, rowY + 5);

                string gamesDir = Path.Combine(_rootDir, "games");
                if (Directory.Exists(gamesDir))
                {
                    foreach (string dir in Directory.GetDirectories(gamesDir))
                    {
                        cmbGameFolder.Items.Add(Path.GetFileName(dir));
                    }
                }

                if (populateDefaultValue)
                {
                    if (cmbGameFolder.Items.Contains("MyDiscFolder"))
                    {
                        cmbGameFolder.Text = "MyDiscFolder";
                    }
                    else if (cmbGameFolder.Items.Count > 0)
                    {
                        cmbGameFolder.SelectedIndex = 0;
                    }
                    else
                    {
                        cmbGameFolder.Text = "MyDiscFolder";
                    }
                }
            }
            else if (_sourceMode == GameSourceMode.InstalledPkg)
            {
                lblFolderLabel.Text = "Title ID PKG:";
                lblPrefix.Text = @"dev_hdd0\game\";
                lblPrefix.Visible = true;
                lblSuffix.Text = @"\USRDIR\EBOOT.BIN";
                lblSuffix.Visible = true;

                cmbGameFolder.Location = new Point(242, rowY);
                cmbGameFolder.Size = new Size(288, 24);
                lblSuffix.Location = new Point(534, rowY + 5);

                string pkgRoot = Path.Combine(_rootDir, @"dev_hdd0\game");
                if (Directory.Exists(pkgRoot))
                {
                    var withEboot = new List<string>();
                    var others = new List<string>();
                    foreach (string dir in Directory.GetDirectories(pkgRoot))
                    {
                        string name = Path.GetFileName(dir);
                        if (File.Exists(Path.Combine(dir, @"USRDIR\EBOOT.BIN")))
                        {
                            withEboot.Add(name);
                        }
                        else
                        {
                            others.Add(name);
                        }
                    }
                    foreach (string item in withEboot) cmbGameFolder.Items.Add(item);
                    if (withEboot.Count == 0)
                    {
                        foreach (string item in others) cmbGameFolder.Items.Add(item);
                    }
                }

                if (populateDefaultValue)
                {
                    if (cmbGameFolder.Items.Count > 0)
                    {
                        cmbGameFolder.SelectedIndex = 0;
                    }
                    else
                    {
                        cmbGameFolder.Text = "TITLEID01";
                    }
                }
            }
            else
            {
                lblFolderLabel.Text = "Path Relatif:";
                lblPrefix.Visible = false;
                lblSuffix.Visible = false;
                cmbGameFolder.Location = new Point(136, rowY);
                cmbGameFolder.Size = new Size(558, 24);

                if (populateDefaultValue)
                {
                    cmbGameFolder.Text = @"dev_hdd0\game\TITLEID01\USRDIR\EBOOT.BIN";
                }
            }
        }

        private string GetEffectiveGameInput()
        {
            string raw = (cmbGameFolder.Text ?? "").Trim().Trim('"');
            if (_sourceMode == GameSourceMode.DiscFolder || _sourceMode == GameSourceMode.InstalledPkg)
            {
                return LauncherCompilerCore.ExtractGameFolderInput(raw);
            }
            return raw.Replace('/', '\\').TrimStart('\\');
        }

        private string GetEffectiveRelativeGamePath()
        {
            return LauncherCompilerCore.BuildRelativeGamePath(_sourceMode, GetEffectiveGameInput());
        }

        private string GetGameParamSfoPath()
        {
            string input = GetEffectiveGameInput();
            if (string.IsNullOrEmpty(input)) return null;

            if (_sourceMode == GameSourceMode.DiscFolder)
            {
                string p = Path.Combine(_rootDir, @"games\" + input + @"\PS3_GAME\PARAM.SFO");
                return File.Exists(p) ? p : null;
            }
            if (_sourceMode == GameSourceMode.InstalledPkg)
            {
                string p = Path.Combine(_rootDir, @"dev_hdd0\game\" + input + @"\PARAM.SFO");
                return File.Exists(p) ? p : null;
            }

            string rel = GetEffectiveRelativeGamePath();
            string full = Path.IsPathRooted(rel) ? rel : Path.Combine(_rootDir, rel);
            string dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir))
            {
                string sameDir = Path.Combine(dir, "PARAM.SFO");
                if (File.Exists(sameDir)) return sameDir;
                string parent = Path.GetDirectoryName(dir);
                if (!string.IsNullOrEmpty(parent))
                {
                    string parentSfo = Path.Combine(parent, "PARAM.SFO");
                    if (File.Exists(parentSfo)) return parentSfo;
                }
            }
            return null;
        }

        private string GetGameIcon0Path()
        {
            string input = GetEffectiveGameInput();
            if (string.IsNullOrEmpty(input)) return null;

            if (_sourceMode == GameSourceMode.DiscFolder)
            {
                string candidate = Path.Combine(_rootDir, @"games\" + input + @"\PS3_GAME\ICON0.PNG");
                return File.Exists(candidate) ? candidate : null;
            }
            if (_sourceMode == GameSourceMode.InstalledPkg)
            {
                string candidate = Path.Combine(_rootDir, @"dev_hdd0\game\" + input + @"\ICON0.PNG");
                return File.Exists(candidate) ? candidate : null;
            }

            string rel = GetEffectiveRelativeGamePath();
            string full = Path.IsPathRooted(rel) ? rel : Path.Combine(_rootDir, rel);
            string dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir))
            {
                string sameDir = Path.Combine(dir, "ICON0.PNG");
                if (File.Exists(sameDir)) return sameDir;
                string parent = Path.GetDirectoryName(dir);
                if (!string.IsNullOrEmpty(parent))
                {
                    string parentIcon = Path.Combine(parent, "ICON0.PNG");
                    if (File.Exists(parentIcon)) return parentIcon;
                }
            }
            return null;
        }

        private void OnGameFolderChanged()
        {
            UpdateGamePreview();
            string icon0 = GetGameIcon0Path();
            btnUseIcon0.Enabled = _templateCaps.HasGamePath && !string.IsNullOrEmpty(icon0);
            if (chkAutoIcon0.Checked) TryAutoApplyIcon0();
        }

        private void TryAutoApplyIcon0()
        {
            if (!_templateCaps.HasGamePath) return;
            string icon0 = GetGameIcon0Path();
            if (!string.IsNullOrEmpty(icon0))
            {
                txtIconSource.Text = icon0;
            }
        }

        private void UseGameIcon0()
        {
            string icon0 = GetGameIcon0Path();
            if (!string.IsNullOrEmpty(icon0))
            {
                txtIconSource.Text = icon0;
            }
        }

        private void ResetToRootIconPng()
        {
            string rootPng = Path.Combine(_rootDir, "icon.png");
            if (File.Exists(rootPng))
            {
                txtIconSource.Text = rootPng;
            }
            else
            {
                string fallbackIco = Path.Combine(_rootDir, "game.ico");
                txtIconSource.Text = File.Exists(fallbackIco) ? fallbackIco : "";
            }
            UpdateIconPreview();
        }

        private void UpdateGamePreview()
        {
            if (!_templateCaps.HasGamePath) return;

            string input = GetEffectiveGameInput();
            if (string.IsNullOrEmpty(input))
            {
                if (_sourceMode == GameSourceMode.InstalledPkg)
                {
                    lblGamePathPreview.Text = @"Path di Launcher: dev_hdd0\game\[TITLE_ID]\USRDIR\EBOOT.BIN";
                    lblGameExistsStatus.Text = "Masukkan Title ID game PKG (misal TITLEID01) di dalam dev_hdd0\\game\\";
                }
                else if (_sourceMode == GameSourceMode.CustomPath)
                {
                    lblGamePathPreview.Text = @"Path di Launcher: [PATH_RELATIF_EBOOT]";
                    lblGameExistsStatus.Text = "Masukkan path relatif terhadap folder root RPCS3.";
                }
                else
                {
                    lblGamePathPreview.Text = @"Path di Launcher: games\[FOLDER_GAME]\PS3_GAME\USRDIR\EBOOT.BIN";
                    lblGameExistsStatus.Text = "Masukkan nama folder game di dalam folder games\\";
                }
                lblGameExistsStatus.ForeColor = Color.FromArgb(180, 83, 9);
                return;
            }

            string relPath = GetEffectiveRelativeGamePath();
            lblGamePathPreview.Text = "Path di Launcher: " + relPath;

            string fullPath = Path.IsPathRooted(relPath) ? relPath : Path.Combine(_rootDir, relPath);
            string sfoTitle = ParamSfoHelper.TryReadTitle(GetGameParamSfoPath());
            string titleSuffix = !string.IsNullOrEmpty(sfoTitle) ? (" | Judul: " + sfoTitle) : "";

            if (File.Exists(fullPath))
            {
                lblGameExistsStatus.Text = "[OK] EBOOT.BIN ditemukan di folder root." + titleSuffix;
                lblGameExistsStatus.ForeColor = Color.FromArgb(21, 128, 61);
            }
            else
            {
                lblGameExistsStatus.Text = "[INFO] EBOOT.BIN belum ada di folder ini (kompilasi tetap dapat dilanjutkan)." + titleSuffix;
                lblGameExistsStatus.ForeColor = Color.FromArgb(100, 116, 139);
            }
        }

        private void SyncOutputNameFromGame()
        {
            string sfoTitle = ParamSfoHelper.TryReadTitle(GetGameParamSfoPath());
            string cleanName = "";
            if (!string.IsNullOrEmpty(sfoTitle))
            {
                cleanName = LauncherCompilerCore.SanitizeFileName(sfoTitle);
            }
            else
            {
                string input = GetEffectiveGameInput();
                if (_sourceMode == GameSourceMode.CustomPath)
                {
                    input = Path.GetFileNameWithoutExtension(input);
                }
                if (!string.IsNullOrEmpty(input))
                {
                    cleanName = Regex.Replace(input, @"\s*\([^)]*\)\s*$", "").Trim();
                    if (string.IsNullOrEmpty(cleanName)) cleanName = input;
                    cleanName = LauncherCompilerCore.SanitizeFileName(cleanName);
                }
            }

            if (!string.IsNullOrEmpty(cleanName))
            {
                txtOutputExe.Text = cleanName + ".exe";
                txtFileDesc.Text = (!string.IsNullOrEmpty(sfoTitle) ? sfoTitle : cleanName) + " Launcher";
            }
        }

        private void UpdateIconPreview()
        {
            if (picIconPreview.Image != null)
            {
                Image old = picIconPreview.Image;
                picIconPreview.Image = null;
                old.Dispose();
            }

            string path = (txtIconSource.Text ?? "").Trim().Trim('"');
            if (string.IsNullOrEmpty(path))
            {
                lblIconInfo.Text = "Tidak ada ikon dipilih (EXE akan dikompilasi tanpa ikon kustom).";
                lblIconInfo.ForeColor = Color.FromArgb(180, 83, 9);
                return;
            }

            if (!Path.IsPathRooted(path)) path = Path.Combine(_rootDir, path);
            if (!File.Exists(path))
            {
                lblIconInfo.Text = "File ikon tidak ditemukan: " + Path.GetFileName(path);
                lblIconInfo.ForeColor = Color.FromArgb(185, 28, 28);
                return;
            }

            try
            {
                Image preview = IconHelper.LoadSourceImage(path);
                picIconPreview.Image = preview;
                lblIconInfo.Text = string.Format("Sumber: {0} ({1} x {2} px) - Fit proporsional tanpa crop.", Path.GetFileName(path), preview.Width, preview.Height);
                lblIconInfo.ForeColor = Color.FromArgb(21, 128, 61);
            }
            catch (Exception ex)
            {
                lblIconInfo.Text = "Gagal memuat pratinjau gambar: " + ex.Message;
                lblIconInfo.ForeColor = Color.FromArgb(185, 28, 28);
            }
        }

        private void BrowseGameFolder()
        {
            if (_sourceMode == GameSourceMode.CustomPath)
            {
                using (OpenFileDialog dlg = new OpenFileDialog())
                {
                    dlg.Title = "Pilih File EBOOT.BIN / .SELF / .BIN Game PS3";
                    dlg.Filter = "PS3 Executable (EBOOT.BIN;*.bin;*.self)|EBOOT.BIN;*.bin;*.self|All Files (*.*)|*.*";
                    dlg.InitialDirectory = _rootDir;
                    if (dlg.ShowDialog(this) == DialogResult.OK)
                    {
                        GameSourceMode detectedMode;
                        string extracted;
                        if (LauncherCompilerCore.TryDetectModeFromPath(dlg.FileName, _rootDir, out detectedMode, out extracted))
                        {
                            SetModeAndInput(detectedMode, extracted);
                        }
                    }
                }
                return;
            }

            using (FolderBrowserDialog dlg = new FolderBrowserDialog())
            {
                if (_sourceMode == GameSourceMode.InstalledPkg)
                {
                    dlg.Description = @"Pilih folder Title ID game PKG (misal di dalam dev_hdd0\game\...)";
                    string pkgRoot = Path.Combine(_rootDir, @"dev_hdd0\game");
                    dlg.SelectedPath = Directory.Exists(pkgRoot) ? pkgRoot : _rootDir;
                }
                else
                {
                    dlg.Description = @"Pilih folder game PS3 (misal di dalam games\...)";
                    string gamesDir = Path.Combine(_rootDir, "games");
                    dlg.SelectedPath = Directory.Exists(gamesDir) ? gamesDir : _rootDir;
                }

                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    GameSourceMode detectedMode;
                    string extracted;
                    if (LauncherCompilerCore.TryDetectModeFromPath(dlg.SelectedPath, _rootDir, out detectedMode, out extracted))
                    {
                        SetModeAndInput(detectedMode, extracted);
                    }
                    else
                    {
                        cmbGameFolder.Text = Path.GetFileName(dlg.SelectedPath.TrimEnd('\\'));
                    }
                }
            }
        }

        private void BrowseOutputExe()
        {
            using (SaveFileDialog dlg = new SaveFileDialog())
            {
                dlg.Title = "Simpan Output Launcher (.exe)";
                dlg.Filter = "Windows Executable (*.exe)|*.exe";
                dlg.InitialDirectory = _rootDir;
                dlg.FileName = string.IsNullOrWhiteSpace(txtOutputExe.Text) ? "Launcher.exe" : Path.GetFileName(txtOutputExe.Text.Trim());
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    txtOutputExe.Text = dlg.FileName;
                }
            }
        }

        private void BrowseIconSource()
        {
            using (OpenFileDialog dlg = new OpenFileDialog())
            {
                dlg.Title = "Pilih Gambar atau File Ikon Launcher";
                dlg.Filter = "Semua Gambar & Ikon (*.png;*.ico;*.jpg;*.jpeg;*.bmp)|*.png;*.ico;*.jpg;*.jpeg;*.bmp|PNG Image (*.png)|*.png|Windows Icon (*.ico)|*.ico|All Files (*.*)|*.*";
                dlg.InitialDirectory = _rootDir;
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    txtIconSource.Text = dlg.FileName;
                }
            }
        }

        private void OpenOutputLocation()
        {
            if (!string.IsNullOrEmpty(_lastCompiledExe) && File.Exists(_lastCompiledExe))
            {
                Process.Start("explorer.exe", "/select,\"" + _lastCompiledExe + "\"");
            }
        }

        private void StartCompileAsync()
        {
            if (_isCompiling) return;

            string cscPath = LauncherCompilerCore.FindCscPath();
            if (string.IsNullOrEmpty(cscPath))
            {
                MessageBox.Show(this, "Compiler csc.exe (.NET Framework v4.0.30319) tidak ditemukan di Windows.", "Compiler Error", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return;
            }

            bool isXmbMode = chkXmbMode.Checked;
            string sourceCs = GetSelectedTemplatePath();
            TemplateCapabilities caps = LauncherCompilerCore.InspectTemplate(sourceCs, isXmbMode);
            GameSourceMode activeMode = _sourceMode;
            string gameInput = GetEffectiveGameInput();
            string relativeGamePath = GetEffectiveRelativeGamePath();
            if (caps.HasGamePath)
            {
                string gameErr = LauncherCompilerCore.ValidateGameInput(activeMode, gameInput);
                if (gameErr != null)
                {
                    MessageBox.Show(this, gameErr, "Validasi Input", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    cmbGameFolder.Focus();
                    return;
                }
                cmbGameFolder.Text = gameInput;
            }

            string outErr = LauncherCompilerCore.ValidateOutputFileName(txtOutputExe.Text);
            if (outErr != null)
            {
                MessageBox.Show(this, outErr, "Validasi Input", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                txtOutputExe.Focus();
                return;
            }

            string outInput = txtOutputExe.Text.Trim().Trim('"');
            if (!outInput.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            {
                outInput += ".exe";
                txtOutputExe.Text = outInput;
            }
            string outputExe = Path.IsPathRooted(outInput) ? outInput : Path.Combine(_rootDir, outInput);

            string iconInput = (txtIconSource.Text ?? "").Trim().Trim('"');
            if (!string.IsNullOrEmpty(iconInput) && !Path.IsPathRooted(iconInput))
            {
                iconInput = Path.Combine(_rootDir, iconInput);
            }
            if (!string.IsNullOrEmpty(iconInput) && !File.Exists(iconInput))
            {
                MessageBox.Show(this, "File gambar/ikon tidak ditemukan:\n" + iconInput, "File Ikon Tidak Ditemukan", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            SaveCurrentPresets();

            LangItem selectedLang = cmbLanguage.SelectedItem as LangItem;
            ushort langId = selectedLang != null ? selectedLang.LangId : (ushort)0x0421;
            string langDisplay = selectedLang != null ? selectedLang.Display : "Default";
            bool multiRes = chkMultiRes.Checked;
            bool saveIcoSideBySide = chkSaveIcoSideBySide.Checked;
            bool optNoGui = chkNoGui.Checked;
            bool optFullscreen = chkFullscreen.Checked;
            bool optGamepadQuit = chkGamepadQuit.Checked;

            string fileDesc = txtFileDesc.Text.Trim();
            string fileVer = string.IsNullOrWhiteSpace(txtFileVersion.Text) ? "1.0.0.0" : txtFileVersion.Text.Trim();
            string prodVer = string.IsNullOrWhiteSpace(txtProductVersion.Text) ? fileVer : txtProductVersion.Text.Trim();
            string prodName = txtProductName.Text.Trim();
            string copyright = txtCopyright.Text.Trim();
            string company = txtCompany.Text.Trim();
            string comments = txtComments.Text.Trim();
            string originalFileName = Path.GetFileName(outputExe);

            _isCompiling = true;
            btnCompile.Enabled = false;
            btnResetPreset.Enabled = false;
            lblStatus.Text = "Sedang mengompilasi launcher di latar belakang...";
            lblStatus.ForeColor = Color.FromArgb(37, 99, 235);

            Thread worker = new Thread(() =>
            {
                string tempDir = Path.Combine(Path.GetTempPath(), "PS3LauncherBuild_" + Guid.NewGuid().ToString("N"));
                try
                {
                    string outputDir = Path.GetDirectoryName(outputExe);
                    if (!Directory.Exists(outputDir)) Directory.CreateDirectory(outputDir);
                    Directory.CreateDirectory(tempDir);

                    string icoToUse = null;
                    if (!string.IsNullOrEmpty(iconInput))
                    {
                        string ext = (Path.GetExtension(iconInput) ?? "").ToLowerInvariant();
                        if (multiRes || ext != ".ico")
                        {
                            icoToUse = Path.Combine(tempDir, "launcher_multi.ico");
                            IconHelper.ConvertImageToMultiResIco(iconInput, icoToUse);

                            if (saveIcoSideBySide)
                            {
                                string savedIco = Path.ChangeExtension(outputExe, ".ico");
                                File.Copy(icoToUse, savedIco, true);
                            }
                        }
                        else
                        {
                            icoToUse = iconInput;
                        }
                    }

                    string patchedCode = LauncherCompilerCore.BuildPatchedSource(
                        sourceCs, isXmbMode, relativeGamePath, optNoGui, optFullscreen, optGamepadQuit,
                        fileDesc, fileVer, prodName, prodVer, copyright, company, comments);
                    string tempCs = Path.Combine(tempDir, "Launcher_TempBuild.cs");
                    File.WriteAllText(tempCs, patchedCode, Encoding.UTF8);

                    StringBuilder args = new StringBuilder();
                    args.Append("/nologo /target:winexe /optimize+ ");
                    if (!string.IsNullOrEmpty(icoToUse))
                    {
                        args.AppendFormat("/win32icon:\"{0}\" ", icoToUse);
                    }
                    args.AppendFormat("/out:\"{0}\" ", outputExe);
                    args.Append("/reference:System.Windows.Forms.dll ");
                    args.AppendFormat("\"{0}\"", tempCs);

                    ProcessStartInfo psi = new ProcessStartInfo();
                    psi.FileName = cscPath;
                    psi.Arguments = args.ToString();
                    psi.UseShellExecute = false;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    psi.CreateNoWindow = true;

                    string stdOut, stdErr;
                    int exitCode;
                    using (Process p = Process.Start(psi))
                    {
                        stdOut = p.StandardOutput.ReadToEnd();
                        stdErr = p.StandardError.ReadToEnd();
                        p.WaitForExit();
                        exitCode = p.ExitCode;
                    }

                    if (exitCode != 0)
                    {
                        string errMsg = (stdOut + "\n" + stdErr).Trim();
                        this.BeginInvoke((Action)(() =>
                        {
                            lblStatus.Text = "Kompilasi gagal!";
                            lblStatus.ForeColor = Color.FromArgb(185, 28, 28);
                            MessageBox.Show(this, "Terjadi kesalahan saat kompilasi csc.exe:\n\n" + errMsg, "Kompilasi Gagal", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        }));
                        return;
                    }

                    VersionResourceHelper.UpdateExeVersionInfo(
                        outputExe,
                        langId,
                        fileDesc,
                        VersionResourceHelper.NormalizeFourPartVersion(fileVer),
                        prodName,
                        prodVer,
                        copyright,
                        company,
                        originalFileName,
                        comments);

                    this.BeginInvoke((Action)(() =>
                    {
                        _lastCompiledExe = outputExe;
                        btnOpenFolder.Enabled = true;
                        lblStatus.Text = "[SUKSES] " + originalFileName + " berhasil dibuat!";
                        lblStatus.ForeColor = Color.FromArgb(21, 128, 61);

                        string targetText = caps.HasGamePath
                            ? relativeGamePath
                            : @"dev_flash\vsh\module\vsh.self (Mode XMB/VSH)";

                        string summary = string.Format(
                            "Launcher berhasil dikompilasi!\n\n" +
                            "Output File : {0}\n" +
                            "Target      : {1}\n" +
                            "Ikon        : {2}\n" +
                            "Bahasa      : {3}",
                            outputExe,
                            targetText,
                            string.IsNullOrEmpty(icoToUse) ? "Tanpa ikon" : (multiRes ? "Multi-Resolusi Hybrid (16-48 DIB + 64-256 PNG)" : Path.GetFileName(icoToUse)),
                            langDisplay
                        );
                        MessageBox.Show(this, summary, "Kompilasi Berhasil", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    }));
                }
                catch (Exception ex)
                {
                    this.BeginInvoke((Action)(() =>
                    {
                        lblStatus.Text = "Terjadi kesalahan saat kompilasi.";
                        lblStatus.ForeColor = Color.FromArgb(185, 28, 28);
                        MessageBox.Show(this, "Error:\n" + ex.Message, "Error Kompilasi", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    }));
                }
                finally
                {
                    try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, true); } catch { }
                    this.BeginInvoke((Action)(() =>
                    {
                        _isCompiling = false;
                        btnCompile.Enabled = true;
                        btnResetPreset.Enabled = true;
                    }));
                }
            });
            worker.IsBackground = true;
            worker.Start();
        }
    }

    public static class Program
    {
        [STAThread]
        public static void Main(string[] args)
        {
            Run(AppDomain.CurrentDomain.BaseDirectory);
        }

        public static void Run(string rootDir)
        {
            try { NativeMethods.SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new LauncherCompilerForm(rootDir));
        }
    }
}
'@

    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $csharpSource
    $rootDir = if ($env:LAUNCHER_ROOT_DIR) { $env:LAUNCHER_ROOT_DIR.TrimEnd('\') } else { (Get-Location).Path }
    $exeTarget = if ($env:LAUNCHER_GUI_EXE) { $env:LAUNCHER_GUI_EXE } else { (Join-Path $rootDir 'Launcher_kompilasi.exe') }

    $running = Get-Process -Name 'Launcher_kompilasi' -ErrorAction SilentlyContinue | Where-Object {
        try { $_.MainModule.FileName -ieq $exeTarget } catch { $true }
    }
    if ($running) {
        Write-Host '[ERROR] Launcher_kompilasi.exe sedang berjalan. Tutup aplikasi GUI terlebih dahulu sebelum kompilasi ulang.' -ForegroundColor Red
        exit 1
    }

    $cscPath = [PS3LauncherCompiler.LauncherCompilerCore]::FindCscPath()
    if (-not $cscPath) {
        Write-Host '[ERROR] Compiler csc.exe (.NET Framework v4.0.30319) tidak ditemukan.' -ForegroundColor Red
        exit 1
    }

    Write-Host '[1/3] Menyiapkan source & ikon multi-resolusi...'
    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ('PS3GuiRebuild_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
    try {
        $tmpCs = Join-Path $tmpDir 'Launcher_kompilasi_gui.cs'
        [System.IO.File]::WriteAllText($tmpCs, $csharpSource, [System.Text.Encoding]::UTF8)

        $icoArg = ''
        $rootPng = Join-Path $rootDir 'icon.png'
        if (Test-Path $rootPng) {
            $tmpIco = Join-Path $tmpDir 'gui_multi.ico'
            [PS3LauncherCompiler.IconHelper]::ConvertImageToMultiResIco($rootPng, $tmpIco)
            $icoArg = '/win32icon:"' + $tmpIco + '"'
            Write-Host '      Menggunakan ikon dari icon.png (16-256 px).'
        } else {
            Write-Host '      [INFO] icon.png tidak ditemukan, kompilasi tanpa ikon kustom.'
        }

        Write-Host '[2/3] Mengompilasi Launcher_kompilasi.exe...'
        $cscArgs = @('/nologo', '/target:winexe', '/optimize+')
        if ($icoArg) { $cscArgs += $icoArg }
        $cscArgs += @('/out:"' + $exeTarget + '"', '/reference:System.Windows.Forms.dll', '/reference:System.Drawing.dll', '"' + $tmpCs + '"')

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $cscPath
        $psi.Arguments = ($cscArgs -join ' ')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $p = [System.Diagnostics.Process]::Start($psi)
        $stdOut = $p.StandardOutput.ReadToEnd()
        $stdErr = $p.StandardError.ReadToEnd()
        $p.WaitForExit()

        if ($p.ExitCode -ne 0) {
            Write-Host '[GAGAL] Terjadi kesalahan saat kompilasi csc.exe:' -ForegroundColor Red
            if ($stdOut) { Write-Host $stdOut }
            if ($stdErr) { Write-Host $stdErr }
            exit 1
        }

        Write-Host '[3/3] Menerapkan properti program Windows...'
        [PS3LauncherCompiler.VersionResourceHelper]::UpdateExeVersionInfo(
            $exeTarget,
            0x0421,
            'PS3 Launcher Compiler (Windows GUI)',
            '1.4.0.0',
            'RPCS3 PS3 Launcher Compiler',
            '1.4.0.0',
            'Copyright (c) 2026',
            'Custom PS3 Launcher',
            'Launcher_kompilasi.exe',
            'Standalone Windows GUI Compiler untuk Launcher PS3 RPCS3'
        )

        Write-Host ''
        Write-Host '[SUKSES] File "Launcher_kompilasi.exe" berhasil dikompilasi ulang!' -ForegroundColor Green
        Write-Host ('         Lokasi : ' + $exeTarget)
        Write-Host ('         Ukuran : ' + (Get-Item $exeTarget).Length + ' byte')

        if ($env:LAUNCH_AFTER -eq '1') {
            Start-Process -FilePath $exeTarget
        }
    }
    finally {
        Remove-Item -Recurse -Force $tmpDir -ErrorAction SilentlyContinue
    }
}
catch {
    Write-Host ('[ERROR] ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
