using System;
using System.Collections.Generic;
using System.IO;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Security.Cryptography;
using System.Runtime.InteropServices;

public class PhotoSig {
    public bool Ok;
    public int Width;
    public int Height;
    public ulong[] DHash;
    public ulong AHash;
}

public static class SweepHelper {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SHFILEOPSTRUCT {
        public IntPtr hwnd;
        public uint wFunc;
        public string pFrom;
        public string pTo;
        public ushort fFlags;
        public bool fAnyOperationsAborted;
        public IntPtr hNameMappings;
        public string lpszProgressTitle;
    }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern int SHFileOperation(ref SHFILEOPSTRUCT op);

    // 丟到資源回收筒。如果檔案太大、回收筒放不下，Windows 會先跳出警告問你，不會默默永久刪除。
    // 回傳 true 代表已經進資源回收筒
    public static bool Recycle(string path, IntPtr hwnd) {
        SHFILEOPSTRUCT op = new SHFILEOPSTRUCT();
        op.hwnd = hwnd;
        op.wFunc = 3; // FO_DELETE
        op.pFrom = path + "\0\0";
        // FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI | FOF_WANTNUKEWARNING
        op.fFlags = (ushort)(0x0040 | 0x0010 | 0x0004 | 0x0400 | 0x4000);
        int r = SHFileOperation(ref op);
        if (r != 0 || op.fAnyOperationsAborted) return false;
        return !File.Exists(path) && !Directory.Exists(path);
    }

    const FileAttributes RecallOnOpen = (FileAttributes)0x40000;
    const FileAttributes RecallOnDataAccess = (FileAttributes)0x400000;

    static bool IsReparse(string path) {
        try { return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0; }
        catch { return true; }
    }

    // OneDrive 等雲端檔案還沒下載到本機時，讀取內容會觸發下載，所以掃描重複檔時要跳過
    public static bool IsCloudOnly(FileInfo fi) {
        try {
            FileAttributes a = fi.Attributes;
            return (a & FileAttributes.Offline) != 0 || (a & RecallOnOpen) != 0 || (a & RecallOnDataAccess) != 0;
        } catch { return true; }
    }

    public static List<FileInfo> ListFiles(string root, string pattern, bool recursive) {
        List<FileInfo> result = new List<FileInfo>();
        if (string.IsNullOrEmpty(root) || !Directory.Exists(root)) return result;
        if (string.IsNullOrEmpty(pattern)) pattern = "*";
        Stack<string> st = new Stack<string>();
        st.Push(root);
        while (st.Count > 0) {
            string d = st.Pop();
            try {
                foreach (string f in Directory.GetFiles(d, pattern)) {
                    try { result.Add(new FileInfo(f)); } catch { }
                }
            } catch { }
            if (!recursive) continue;
            try {
                foreach (string s in Directory.GetDirectories(d)) {
                    if (!IsReparse(s)) st.Push(s);
                }
            } catch { }
        }
        return result;
    }

    // 回傳 {總大小, 檔案數}，只算 minAgeHours 小時以前修改的檔案
    public static long[] Measure(string root, string pattern, bool recursive, double minAgeHours) {
        long size = 0, count = 0;
        DateTime cutoff = DateTime.Now.AddHours(-minAgeHours);
        foreach (FileInfo fi in ListFiles(root, pattern, recursive)) {
            try {
                if (fi.LastWriteTime <= cutoff) { size += fi.Length; count++; }
            } catch { }
        }
        return new long[] { size, count };
    }

    // 回傳 {總大小, 檔案數, 最新檔案修改時間 ticks}
    public static long[] DirStats(string root) {
        long size = 0, count = 0, newest = 0;
        foreach (FileInfo fi in ListFiles(root, "*", true)) {
            try {
                size += fi.Length; count++;
                long t = fi.LastWriteTime.Ticks;
                if (t > newest) newest = t;
            } catch { }
        }
        if (newest == 0) {
            try { newest = Directory.GetLastWriteTime(root).Ticks; } catch { }
        }
        return new long[] { size, count, newest };
    }

    // 直接刪除（只用在暫存檔與快取），回傳 {釋放大小, 刪除數, 失敗數}
    public static long[] Clean(string root, string pattern, bool recursive, double minAgeHours) {
        long freed = 0, deleted = 0, failed = 0;
        DateTime cutoff = DateTime.Now.AddHours(-minAgeHours);
        foreach (FileInfo fi in ListFiles(root, pattern, recursive)) {
            try {
                if (fi.LastWriteTime > cutoff) continue;
                long len = fi.Length;
                if ((fi.Attributes & FileAttributes.ReadOnly) != 0) fi.Attributes = FileAttributes.Normal;
                fi.Delete();
                freed += len; deleted++;
            } catch { failed++; }
        }
        if (recursive && Directory.Exists(root)) {
            List<string> dirs = new List<string>();
            Stack<string> st = new Stack<string>();
            st.Push(root);
            while (st.Count > 0) {
                string d = st.Pop();
                try {
                    foreach (string s in Directory.GetDirectories(d)) {
                        if (!IsReparse(s)) { dirs.Add(s); st.Push(s); }
                    }
                } catch { }
            }
            for (int i = dirs.Count - 1; i >= 0; i--) {
                try {
                    if (Directory.GetFileSystemEntries(dirs[i]).Length == 0) Directory.Delete(dirs[i], false);
                } catch { }
            }
        }
        return new long[] { freed, deleted, failed };
    }

    // maxBytes <= 0 表示整個檔案
    public static string HashFile(string path, long maxBytes) {
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16))
            using (SHA256 sha = SHA256.Create()) {
                byte[] buf = new byte[1 << 16];
                long total = 0;
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0) {
                    if (maxBytes > 0 && total + n > maxBytes) n = (int)(maxBytes - total);
                    sha.TransformBlock(buf, 0, n, null, 0);
                    total += n;
                    if (maxBytes > 0 && total >= maxBytes) break;
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return BitConverter.ToString(sha.Hash).Replace("-", "");
            }
        } catch { return null; }
    }

    static void Gray(Bitmap b, double[,] g) {
        for (int y = 0; y < b.Height; y++)
            for (int x = 0; x < b.Width; x++) {
                Color c = b.GetPixel(x, y);
                g[x, y] = 0.299 * c.R + 0.587 * c.G + 0.114 * c.B;
            }
    }

    // 依 EXIF 方向把正方形小圖轉正（逐點複製，避免某些環境 RotateFlip 的問題）
    static Bitmap Orient(Bitmap src, int orient) {
        if (orient < 2 || orient > 8) return src;
        int n = src.Width;
        Bitmap dst = new Bitmap(n, n, PixelFormat.Format24bppRgb);
        for (int y = 0; y < n; y++) {
            for (int x = 0; x < n; x++) {
                int sx = x, sy = y;
                switch (orient) {
                    case 2: sx = n - 1 - x; sy = y; break;
                    case 3: sx = n - 1 - x; sy = n - 1 - y; break;
                    case 4: sx = x; sy = n - 1 - y; break;
                    case 5: sx = y; sy = x; break;
                    case 6: sx = y; sy = n - 1 - x; break;
                    case 7: sx = n - 1 - y; sy = n - 1 - x; break;
                    case 8: sx = n - 1 - y; sy = x; break;
                }
                dst.SetPixel(x, y, src.GetPixel(sx, sy));
            }
        }
        return dst;
    }

    static Bitmap Scale(Image src, int w, int h) {
        Bitmap b = new Bitmap(w, h, PixelFormat.Format24bppRgb);
        using (Graphics g = Graphics.FromImage(b)) {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.CompositingQuality = CompositingQuality.HighQuality;
            g.Clear(Color.White);
            using (ImageAttributes ia = new ImageAttributes()) {
                ia.SetWrapMode(WrapMode.TileFlipXY);
                g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel, ia);
            }
        }
        return b;
    }

    // 算出照片的「畫面指紋」：256 位元 dHash + 64 位元 aHash，並依 EXIF 方向轉正
    public static PhotoSig GetPhotoSig(string path) {
        PhotoSig s = new PhotoSig();
        try {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (Image img = Image.FromStream(fs, false, false)) {
                int w = img.Width, h = img.Height;
                int orient = 1;
                foreach (int id in img.PropertyIdList) {
                    if (id == 0x0112) {
                        PropertyItem p = img.GetPropertyItem(id);
                        if (p.Value != null && p.Value.Length >= 2) orient = ReadOrientation(p.Value);
                    }
                }
                using (Bitmap mid = Scale(img, 64, 64)) {
                    if (orient >= 5 && orient <= 8) { int t = w; w = h; h = t; }
                    Bitmap fixedMid = Orient(mid, orient);
                    try {
                    using (Bitmap d = Scale(fixedMid, 17, 16))
                    using (Bitmap a = Scale(fixedMid, 8, 8)) {
                        double[,] gd = new double[17, 16];
                        Gray(d, gd);
                        s.DHash = new ulong[4];
                        int bit = 0;
                        for (int y = 0; y < 16; y++) {
                            for (int x = 0; x < 16; x++) {
                                if (gd[x, y] > gd[x + 1, y]) s.DHash[bit / 64] |= (1UL << (bit % 64));
                                bit++;
                            }
                        }
                        double[,] ga = new double[8, 8];
                        Gray(a, ga);
                        double mean = 0;
                        for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) mean += ga[x, y];
                        mean /= 64.0;
                        for (int y = 0; y < 8; y++)
                            for (int x = 0; x < 8; x++)
                                if (ga[x, y] > mean) s.AHash |= (1UL << (y * 8 + x));
                    }
                    } finally { if (!object.ReferenceEquals(fixedMid, mid)) fixedMid.Dispose(); }
                }
                s.Width = w; s.Height = h;
                s.Ok = w > 0 && h > 0;
            }
        } catch { s.Ok = false; }
        return s;
    }

    // GDI+ 通常給小端序，有些環境給原始大端序，兩種都處理
    public static int ReadOrientation(byte[] v) {
        int le = v[0] | (v[1] << 8);
        if (le >= 1 && le <= 8) return le;
        int be = (v[0] << 8) | v[1];
        if (be >= 1 && be <= 8) return be;
        return 1;
    }

    public static int PopCount(ulong x) {
        int c = 0;
        while (x != 0) { x &= x - 1; c++; }
        return c;
    }

    static int Find(int[] p, int i) {
        while (p[i] != i) { p[i] = p[p[i]]; i = p[i]; }
        return i;
    }

    // 回傳每張照片所屬的群組編號；畫面指紋差距在門檻內且長寬比相同才算同一張
    public static int[] GroupPhotos(PhotoSig[] sigs, int maxD, int maxA) {
        int n = sigs.Length;
        int[] p = new int[n];
        for (int i = 0; i < n; i++) p[i] = i;
        for (int i = 0; i < n; i++) {
            PhotoSig a = sigs[i];
            if (a == null || !a.Ok) continue;
            double ra = (double)a.Width / a.Height;
            for (int j = i + 1; j < n; j++) {
                PhotoSig b = sigs[j];
                if (b == null || !b.Ok) continue;
                double rb = (double)b.Width / b.Height;
                if (Math.Abs(ra - rb) / Math.Max(ra, rb) > 0.02) continue;
                if (PopCount(a.AHash ^ b.AHash) > maxA) continue;
                int dd = 0;
                for (int k = 0; k < 4 && dd <= maxD; k++) dd += PopCount(a.DHash[k] ^ b.DHash[k]);
                if (dd > maxD) continue;
                int ri = Find(p, i), rj = Find(p, j);
                if (ri != rj) p[rj] = ri;
            }
        }
        int[] r = new int[n];
        for (int i = 0; i < n; i++) r[i] = Find(p, i);
        return r;
    }
}

namespace ZiUi {
    using System;
    using System.Drawing;
    using System.Drawing.Drawing2D;
    using System.Windows.Forms;
    using System.Globalization;
    using System.Collections.Generic;

    public static class Gfx {
        public static GraphicsPath Round(RectangleF r, float rad) {
            GraphicsPath p = new GraphicsPath();
            float d = rad * 2;
            if (rad <= 0.5f) { p.AddRectangle(r); return p; }
            if (d > r.Width) d = r.Width;
            if (d > r.Height) d = r.Height;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
        public static Color ParentBack(Control c) {
            Control p = c.Parent;
            while (p != null && p.BackColor.A < 255) p = p.Parent;
            return p == null ? SystemColors.Control : p.BackColor;
        }
        public static Color Mix(Color a, Color b, double t) {
            return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
        }
        public static Color Shade(Color c, double f) {
            return Color.FromArgb(c.A, (int)Math.Min(255, c.R * f), (int)Math.Min(255, c.G * f), (int)Math.Min(255, c.B * f));
        }
        public static void FillRound(Graphics g, Rectangle r, int rad, Color fill, Color border) {
            SmoothingMode old = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            RectangleF rf = new RectangleF(r.X + 0.5f, r.Y + 0.5f, r.Width - 1f, r.Height - 1f);
            using (GraphicsPath p = Round(rf, rad)) {
                using (SolidBrush b = new SolidBrush(fill)) g.FillPath(b, p);
                if (!border.IsEmpty) using (Pen pen = new Pen(border)) g.DrawPath(pen, p);
            }
            g.SmoothingMode = old;
        }

        // 24x24 的 SVG 路徑（M L H V C A Z，大小寫都支援）畫成線條圖示
        public static GraphicsPath ParsePath(string d) {
            GraphicsPath path = new GraphicsPath();
            List<string> tok = new List<string>();
            int i = 0;
            while (i < d.Length) {
                char ch = d[i];
                if (char.IsLetter(ch) && ch != 'e' && ch != 'E') { tok.Add(ch.ToString()); i++; continue; }
                if (ch == '-' || ch == '.' || char.IsDigit(ch)) {
                    int j = i + 1; bool dot = ch == '.';
                    while (j < d.Length) {
                        char c2 = d[j];
                        if (char.IsDigit(c2)) { j++; continue; }
                        if (c2 == '.' && !dot) { dot = true; j++; continue; }
                        if ((c2 == 'e' || c2 == 'E') && j + 1 < d.Length) { j += 2; continue; }
                        break;
                    }
                    tok.Add(d.Substring(i, j - i)); i = j; continue;
                }
                i++;
            }
            float cx = 0, cy = 0, sx = 0, sy = 0;
            string cmd = "M";
            int k = 0;
            Func<float> num = delegate { return float.Parse(tok[k++], CultureInfo.InvariantCulture); };
            while (k < tok.Count) {
                if (char.IsLetter(tok[k][0])) { cmd = tok[k]; k++; }
                bool rel = char.IsLower(cmd[0]);
                switch (char.ToUpper(cmd[0])) {
                    case 'M': {
                        float x = num(), y = num();
                        if (rel) { x += cx; y += cy; }
                        path.StartFigure(); cx = sx = x; cy = sy = y;
                        cmd = rel ? "l" : "L";
                        break;
                    }
                    case 'L': {
                        float x = num(), y = num();
                        if (rel) { x += cx; y += cy; }
                        path.AddLine(cx, cy, x, y); cx = x; cy = y; break;
                    }
                    case 'H': { float x = num(); if (rel) x += cx; path.AddLine(cx, cy, x, cy); cx = x; break; }
                    case 'V': { float y = num(); if (rel) y += cy; path.AddLine(cx, cy, cx, y); cy = y; break; }
                    case 'C': {
                        float x1 = num(), y1 = num(), x2 = num(), y2 = num(), x = num(), y = num();
                        if (rel) { x1 += cx; y1 += cy; x2 += cx; y2 += cy; x += cx; y += cy; }
                        path.AddBezier(cx, cy, x1, y1, x2, y2, x, y); cx = x; cy = y; break;
                    }
                    case 'A': {
                        float rx = num(), ry = num(); num(); float la = num(), sw = num(); float x = num(), y = num();
                        if (rel) { x += cx; y += cy; }
                        AddArc(path, cx, cy, rx, ry, la != 0, sw != 0, x, y); cx = x; cy = y; break;
                    }
                    case 'Z': { path.CloseFigure(); cx = sx; cy = sy; break; }
                    default: k++; break;
                }
            }
            return path;
        }
        static void AddArc(GraphicsPath path, double x1, double y1, double rx, double ry, bool large, bool sweep, double x2, double y2) {
            if (rx == 0 || ry == 0) { path.AddLine((float)x1, (float)y1, (float)x2, (float)y2); return; }
            double dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
            double lam = dx * dx / (rx * rx) + dy * dy / (ry * ry);
            if (lam > 1) { rx *= Math.Sqrt(lam); ry *= Math.Sqrt(lam); }
            double num = rx * rx * ry * ry - rx * rx * dy * dy - ry * ry * dx * dx;
            double den = rx * rx * dy * dy + ry * ry * dx * dx;
            double co = Math.Sqrt(Math.Max(0, num / den));
            if (large == sweep) co = -co;
            double cxp = co * rx * dy / ry, cyp = -co * ry * dx / rx;
            double ccx = cxp + (x1 + x2) / 2, ccy = cyp + (y1 + y2) / 2;
            double a1 = Math.Atan2((dy - cyp) / ry, (dx - cxp) / rx);
            double a2 = Math.Atan2((-dy - cyp) / ry, (-dx - cxp) / rx);
            double da = a2 - a1;
            if (sweep && da < 0) da += 2 * Math.PI;
            if (!sweep && da > 0) da -= 2 * Math.PI;
            path.AddArc((float)(ccx - rx), (float)(ccy - ry), (float)(2 * rx), (float)(2 * ry), (float)(a1 * 180 / Math.PI), (float)(da * 180 / Math.PI));
        }
        public static Bitmap Icon(string d, int size, Color color, float stroke) {
            Bitmap bmp = new Bitmap(size, size);
            using (Graphics g = Graphics.FromImage(bmp)) {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.ScaleTransform(size / 24f, size / 24f);
                using (GraphicsPath p = ParsePath(d))
                using (Pen pen = new Pen(color, stroke)) {
                    pen.StartCap = LineCap.Round; pen.EndCap = LineCap.Round; pen.LineJoin = LineJoin.Round;
                    g.DrawPath(pen, p);
                }
            }
            return bmp;
        }
    }

    // 圓角區塊：BackColor 是區塊本身的顏色，四個角用外層的底色補上
    public class RoundPanel : Panel {
        int radius = 16; Color border = Color.Empty;
        public int Radius { get { return radius; } set { radius = value; Invalidate(); } }
        public Color BorderColor { get { return border; } set { border = value; Invalidate(); } }
        public RoundPanel() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
        }
        protected override void OnPaintBackground(PaintEventArgs e) {
            e.Graphics.Clear(Gfx.ParentBack(this));
            Gfx.FillRound(e.Graphics, ClientRectangle, radius, BackColor, border);
        }
    }

    public class RoundButton : Button {
        int radius = 10; Color border = Color.Empty; Color hoverColor = Color.Empty;
        bool hover;
        public int Radius { get { return radius; } set { radius = value; Invalidate(); } }
        public Color BorderColor { get { return border; } set { border = value; Invalidate(); } }
        public Color HoverColor { get { return hoverColor; } set { hoverColor = value; Invalidate(); } }
        public bool LeftAlign { get; set; }
        string badge = "";
        public string Badge { get { return badge; } set { badge = value ?? ""; Invalidate(); } }
        public Font BadgeFont { get; set; }
        public int IconGap { get; set; }
        public RoundButton() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            Cursor = Cursors.Hand;
            IconGap = 10;
        }
        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
        const TextFormatFlags TF = TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding | TextFormatFlags.VerticalCenter | TextFormatFlags.Left;
        protected override void OnPaint(PaintEventArgs e) {
            Graphics g = e.Graphics;
            g.Clear(Gfx.ParentBack(this));
            Color fill = BackColor;
            if (hover && Enabled) fill = hoverColor.IsEmpty ? Gfx.Shade(BackColor, 0.94) : hoverColor;
            Color fore = Enabled ? ForeColor : Gfx.Mix(ForeColor, BackColor, 0.55);
            Gfx.FillRound(g, ClientRectangle, radius, fill, border);
            Size ts = TextRenderer.MeasureText(g, Text, Font, new Size(int.MaxValue, int.MaxValue), TF);
            int iw = Image != null ? Image.Width + IconGap : 0;
            int x = LeftAlign ? Padding.Left : Math.Max(0, (Width - iw - ts.Width) / 2);
            if (Image != null) { g.DrawImage(Image, x, (Height - Image.Height) / 2, Image.Width, Image.Height); x += iw; }
            int bw = 0;
            if (badge.Length > 0) {
                Font bf = BadgeFont ?? Font;
                bw = TextRenderer.MeasureText(g, badge, bf, new Size(int.MaxValue, int.MaxValue), TF).Width;
                TextRenderer.DrawText(g, badge, bf, new Rectangle(Width - Padding.Right - bw, 0, bw, Height), Gfx.Mix(fore, fill, 0.15), TF);
                bw += 8;
            }
            TextRenderer.DrawText(g, Text, Font, new Rectangle(x, 0, Math.Max(1, Width - x - bw - Padding.Right), Height), fore, TF | TextFormatFlags.EndEllipsis);
            if (Focused && ShowFocusCues) {
                Rectangle fr = ClientRectangle; fr.Inflate(-3, -3);
                using (GraphicsPath p = Gfx.Round(fr, Math.Max(2, radius - 3)))
                using (Pen pen = new Pen(fore, 1.5f)) {
                    pen.DashStyle = DashStyle.Dot;
                    g.SmoothingMode = SmoothingMode.AntiAlias; g.DrawPath(pen, p);
                }
            }
        }
        public override Size GetPreferredSize(Size proposedSize) {
            Size ts = TextRenderer.MeasureText(Text, Font, new Size(int.MaxValue, int.MaxValue), TF);
            int iw = Image != null ? Image.Width + IconGap : 0;
            int ih = Image != null ? Image.Height : 0;
            Size ps = new Size(ts.Width + iw + Padding.Horizontal + 24, Math.Max(ts.Height, ih) + Padding.Vertical + 16);
            if (ps.Width < MinimumSize.Width) ps.Width = MinimumSize.Width;
            if (ps.Height < MinimumSize.Height) ps.Height = MinimumSize.Height;
            return ps;
        }
    }

    // 頁面容器：取代 TabControl，一次只顯示一頁
    public class PageHost : Panel {
        public List<Panel> Pages = new List<Panel>();
        int sel = -1;
        public event EventHandler SelectedIndexChanged;
        public PageHost() { DoubleBuffered = true; }
        public void AddPage(Panel p) {
            p.Dock = DockStyle.Fill; p.Visible = false;
            Pages.Add(p); Controls.Add(p);
            if (sel < 0) SelectedIndex = 0;
        }
        public int SelectedIndex {
            get { return sel; }
            set {
                if (value < 0 || value >= Pages.Count) return;
                if (value == sel) return;
                SuspendLayout();
                Pages[value].Visible = true;
                for (int i = 0; i < Pages.Count; i++) if (i != value) Pages[i].Visible = false;
                ResumeLayout();
                sel = value;
                if (SelectedIndexChanged != null) SelectedIndexChanged(this, EventArgs.Empty);
            }
        }
    }

    public class SlimBar : Control {
        int val;
        public Color TrackColor = Color.FromArgb(227, 236, 231);
        public Color FillColor = Color.FromArgb(61, 138, 102);
        public SlimBar() { SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true); }
        public int Value { get { return val; } set { val = Math.Max(0, Math.Min(100, value)); Invalidate(); } }
        protected override void OnPaint(PaintEventArgs e) {
            e.Graphics.Clear(Gfx.ParentBack(this));
            if (val <= 0) return;
            int r = Height / 2;
            Gfx.FillRound(e.Graphics, ClientRectangle, r, TrackColor, Color.Empty);
            int w = Math.Max(Height, Width * val / 100);
            Gfx.FillRound(e.Graphics, new Rectangle(0, 0, w, Height), r, FillColor, Color.Empty);
        }
    }

    // 自己畫的勾選框（20px 圓角方框）
    public class FlatCheck : CheckBox {
        public Color BoxColor = Color.FromArgb(61, 138, 102);
        public Color LineColor = Color.FromArgb(150, 178, 164);
        public FlatCheck() {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.UserPaint, true);
            Cursor = Cursors.Hand; AutoSize = false;
        }
        public static void DrawBox(Graphics g, Rectangle r, bool on, bool enabled, Color box, Color line) {
            Color fill = on ? box : Color.White;
            if (!enabled) fill = on ? Color.FromArgb(140, box) : Color.FromArgb(240, 240, 240);
            Gfx.FillRound(g, r, Math.Max(3, r.Width / 5), fill, on ? Color.Empty : line);
            if (on) {
                SmoothingMode old = g.SmoothingMode; g.SmoothingMode = SmoothingMode.AntiAlias;
                using (Pen p = new Pen(Color.White, Math.Max(2f, r.Width / 9f))) {
                    p.StartCap = LineCap.Round; p.EndCap = LineCap.Round; p.LineJoin = LineJoin.Round;
                    g.DrawLines(p, new PointF[] {
                        new PointF(r.X + r.Width * 0.24f, r.Y + r.Height * 0.52f),
                        new PointF(r.X + r.Width * 0.43f, r.Y + r.Height * 0.70f),
                        new PointF(r.X + r.Width * 0.77f, r.Y + r.Height * 0.32f) });
                }
                g.SmoothingMode = old;
            }
        }
        protected override void OnPaint(PaintEventArgs e) {
            Graphics g = e.Graphics; g.Clear(Gfx.ParentBack(this));
            int bs = (int)(20 * g.DpiX / 96f);
            Rectangle box = new Rectangle(0, (Height - bs) / 2, bs, bs);
            DrawBox(g, box, Checked, Enabled, BoxColor, LineColor);
            int x = bs + (int)(12 * g.DpiX / 96f);
            TextRenderer.DrawText(g, Text, Font, new Rectangle(x, 0, Width - x, Height), Enabled ? ForeColor : Color.Gray,
                TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            if (Focused && ShowFocusCues) { Rectangle f = box; f.Inflate(2, 2); ControlPaint.DrawFocusRectangle(g, f); }
        }
    }

    // 一般清理的清單：每列兩行（名稱＋說明），右邊長條和大小，整列點一下就勾選
    // SubItems：0 名稱、1 大小、2 檔案數、3 說明；Name 放長條比例（0~1）；ForeColor 是灰色代表需要系統管理員
    public class CheckList : ListView {
        public Font NameFont, DescFont, SizeFont;
        public Color TextColor = Color.FromArgb(19, 36, 27);
        public Color MutedColor = Color.FromArgb(90, 107, 98);
        public Color BoxColor = Color.FromArgb(61, 138, 102);
        public Color LineColor = Color.FromArgb(150, 178, 164);
        public Color BarOn = Color.FromArgb(111, 191, 151);
        public Color BarOff = Color.FromArgb(211, 233, 220);
        public Color RowLine = Color.FromArgb(232, 240, 235);
        public Color SelColor = Color.FromArgb(238, 247, 242);
        float k = 1f;
        public CheckList() {
            SetStyle(ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint, true);
            View = View.Details; OwnerDraw = true; CheckBoxes = true; FullRowSelect = true;
            HeaderStyle = ColumnHeaderStyle.None; BorderStyle = BorderStyle.None; MultiSelect = false; HideSelection = true;
            using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) k = g.DpiX / 96f;
            ImageList il = new ImageList(); il.ImageSize = new Size(1, (int)(66 * k)); SmallImageList = il;
            Columns.Add("", 100);
        }
        int S(float v) { return (int)(v * k); }
        protected override void OnResize(EventArgs e) {
            base.OnResize(e);
            if (Columns.Count > 0) Columns[0].Width = Math.Max(S(200), ClientSize.Width);
        }
        static bool Locked(ListViewItem it) { return it.ForeColor.ToArgb() == Color.Gray.ToArgb(); }
        protected override void WndProc(ref Message m) {
            if (m.Msg == 0x201 || m.Msg == 0x203) {
                int lp = m.LParam.ToInt32();
                Point pt = new Point((short)(lp & 0xFFFF), (short)((lp >> 16) & 0xFFFF));
                ListViewItem it = GetItemAt(pt.X, pt.Y);
                if (it != null) {
                    Focus(); it.Selected = true; it.Focused = true;
                    if (!Locked(it)) it.Checked = !it.Checked;
                    Invalidate(it.Bounds);
                    return;
                }
            }
            base.WndProc(ref m);
        }
        protected override void OnDrawColumnHeader(DrawListViewColumnHeaderEventArgs e) { e.DrawDefault = true; }
        protected override void OnDrawItem(DrawListViewItemEventArgs e) { }
        static Color Fade(Color c, bool locked) { return locked ? Gfx.Mix(c, Color.White, 0.5) : c; }
        protected override void OnDrawSubItem(DrawListViewSubItemEventArgs e) {
            if (e.ColumnIndex != 0) return;
            Graphics g = e.Graphics; ListViewItem it = e.Item;
            Rectangle b = it.Bounds; b.Width = ClientSize.Width;
            bool locked = Locked(it);
            using (SolidBrush bg = new SolidBrush(it.Selected && Focused ? SelColor : Color.White)) g.FillRectangle(bg, b);
            using (Pen ln = new Pen(RowLine)) g.DrawLine(ln, b.Left, b.Bottom - 1, b.Right, b.Bottom - 1);
            int pad = S(22), bs = S(20);
            FlatCheck.DrawBox(g, new Rectangle(b.X + pad, b.Y + (b.Height - bs) / 2, bs, bs), it.Checked, !locked, BoxColor, LineColor);
            int sizeW = S(124), barW = S(160), gap = S(14);
            int right = b.Right - pad;
            int sizeX = right - sizeW;
            int barX = sizeX - gap - barW;
            bool showBar = barX > b.X + S(300);
            int textX = b.X + pad + bs + gap;
            int textR = (showBar ? barX : sizeX) - gap;
            string size = it.SubItems.Count > 1 ? it.SubItems[1].Text : "";
            string desc = it.SubItems.Count > 3 ? it.SubItems[3].Text : "";
            Font nf = NameFont ?? Font, df = DescFont ?? Font, sf = SizeFont ?? Font;
            int nh = TextRenderer.MeasureText("Ag", nf).Height, dh = TextRenderer.MeasureText("Ag", df).Height;
            int top = b.Y + (b.Height - nh - dh) / 2;
            TextFormatFlags tf = TextFormatFlags.Left | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPadding;
            TextRenderer.DrawText(g, it.Text, nf, new Rectangle(textX, top, Math.Max(1, textR - textX), nh), Fade(TextColor, locked), tf);
            TextRenderer.DrawText(g, desc, df, new Rectangle(textX, top + nh, Math.Max(1, textR - textX), dh), Fade(MutedColor, locked), tf);
            if (showBar) {
                int bh = S(8);
                Rectangle track = new Rectangle(barX, b.Y + (b.Height - bh) / 2, barW, bh);
                Gfx.FillRound(g, track, bh / 2, Fade(BarOff, locked), Color.Empty);
                double ratio = 0; double.TryParse(it.Name, NumberStyles.Float, CultureInfo.InvariantCulture, out ratio);
                if (ratio > 0 && !locked) {
                    int w = Math.Max(bh, (int)(barW * Math.Min(1, ratio)));
                    Gfx.FillRound(g, new Rectangle(barX, track.Y, w, bh), bh / 2, it.Checked ? BarOn : BarOff, Color.Empty);
                }
            }
            TextRenderer.DrawText(g, size, sf, new Rectangle(sizeX, b.Y, sizeW, b.Height), Fade(TextColor, locked),
                TextFormatFlags.Right | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
        }
    }

    // 下拉選單按鈕：外觀像設計稿的圓角選擇框，點了跳出選單
    public class DropButton : RoundButton {
        public List<string> Options = new List<string>();
        int idx;
        public event EventHandler SelectedIndexChanged;
        public DropButton() { LeftAlign = true; }
        public int SelectedIndex {
            get { return idx; }
            set { idx = value; Text = (idx >= 0 && idx < Options.Count) ? Options[idx] : ""; Invalidate(); if (SelectedIndexChanged != null) SelectedIndexChanged(this, EventArgs.Empty); }
        }
        protected override void OnClick(EventArgs e) {
            base.OnClick(e);
            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Font = Font; menu.ShowImageMargin = false;
            menu.MaximumSize = new Size(Width, (int)(360 * DeviceDpiScale()));
            for (int i = 0; i < Options.Count; i++) {
                ToolStripMenuItem mi = new ToolStripMenuItem(Options[i]);
                mi.Tag = i; mi.AutoSize = false; mi.Size = new Size(Width - 4, Height - 8);
                if (i == idx) mi.Font = new Font(Font, FontStyle.Bold);
                mi.Click += delegate(object s, EventArgs a) { SelectedIndex = (int)((ToolStripMenuItem)s).Tag; };
                menu.Items.Add(mi);
            }
            menu.Show(this, new Point(0, Height));
        }
        float DeviceDpiScale() { using (Graphics g = CreateGraphics()) return g.DpiX / 96f; }
        protected override void OnPaint(PaintEventArgs e) {
            base.OnPaint(e);
            int s = Height / 6;
            int cx = Width - Padding.Right - s * 2, cy = Height / 2;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (Pen p = new Pen(ForeColor, 1.8f)) {
                p.StartCap = LineCap.Round; p.EndCap = LineCap.Round;
                e.Graphics.DrawLines(p, new Point[] { new Point(cx - s, cy - s / 2), new Point(cx, cy + s / 2), new Point(cx + s, cy - s / 2) });
            }
        }
    }
}

