namespace Limon;

/// <summary>
/// 二维码编码（启用两步验证时显示 otpauth:// 地址）：字节模式、纠错等级 M、版本 1–15，按罚分选掩码。
/// 算法照 Project Nayuki 的 QR Code generator（MIT）精简而来。纯逻辑，单元测试覆盖。
/// </summary>
internal sealed class QrCode
{
    public readonly int Version;
    public readonly int Size;
    private readonly bool[,] modules;
    private readonly bool[,] isFunction;

    public bool this[int x, int y] => modules[y, x];

    private static readonly int[] EccPerBlockM = { -1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24 };
    private static readonly int[] BlocksM = { -1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10 };

    public static QrCode Encode(string text) => Encode(System.Text.Encoding.UTF8.GetBytes(text));

    public static QrCode Encode(byte[] data)
    {
        for (var v = 1; v <= 15; v++)
        {
            var capacityBits = DataCodewords(v) * 8;
            var used = 4 + (v < 10 ? 8 : 16) + data.Length * 8;
            if (used <= capacityBits) return new QrCode(v, data);
        }
        throw new ArgumentException("内容太长，放不进二维码");
    }

    public static int RawDataModules(int ver)
    {
        var r = (16 * ver + 128) * ver + 64;
        if (ver >= 2)
        {
            var n = ver / 7 + 2;
            r -= (25 * n - 10) * n - 55;
            if (ver >= 7) r -= 36;
        }
        return r;
    }

    public static int DataCodewords(int ver) => RawDataModules(ver) / 8 - EccPerBlockM[ver] * BlocksM[ver];

    private QrCode(int ver, byte[] data)
    {
        Version = ver;
        Size = ver * 4 + 17;
        modules = new bool[Size, Size];
        isFunction = new bool[Size, Size];

        // 数据码字
        var bits = new List<bool>();
        void Append(int val, int len)
        {
            for (var i = len - 1; i >= 0; i--) bits.Add(((val >> i) & 1) != 0);
        }
        Append(4, 4);
        Append(data.Length, ver < 10 ? 8 : 16);
        foreach (var b in data) Append(b, 8);
        var cap = DataCodewords(ver) * 8;
        Append(0, Math.Min(4, cap - bits.Count));
        Append(0, (8 - bits.Count % 8) % 8);
        for (var pad = 0xEC; bits.Count < cap; pad ^= 0xEC ^ 0x11) Append(pad, 8);
        var cw = new byte[bits.Count / 8];
        for (var i = 0; i < bits.Count; i++) if (bits[i]) cw[i >> 3] |= (byte)(1 << (7 - (i & 7)));

        DrawFunctionPatterns();
        DrawCodewords(AddEcc(cw));
        var best = 0;
        var min = int.MaxValue;
        for (var m = 0; m < 8; m++)
        {
            ApplyMask(m);
            DrawFormatBits(m);
            var p = Penalty();
            if (p < min)
            {
                min = p;
                best = m;
            }
            ApplyMask(m);
        }
        ApplyMask(best);
        DrawFormatBits(best);
    }

    private void Set(int x, int y, bool dark)
    {
        modules[y, x] = dark;
        isFunction[y, x] = true;
    }

    private void DrawFunctionPatterns()
    {
        for (var i = 0; i < Size; i++)
        {
            Set(6, i, i % 2 == 0);
            Set(i, 6, i % 2 == 0);
        }
        Finder(3, 3);
        Finder(Size - 4, 3);
        Finder(3, Size - 4);
        var pos = AlignmentPositions();
        var n = pos.Count;
        for (var i = 0; i < n; i++)
        for (var j = 0; j < n; j++)
        {
            if ((i == 0 && j == 0) || (i == 0 && j == n - 1) || (i == n - 1 && j == 0)) continue;
            for (var dy = -2; dy <= 2; dy++)
            for (var dx = -2; dx <= 2; dx++)
                Set(pos[i] + dx, pos[j] + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
        }
        DrawFormatBits(0);
        if (Version >= 7)
        {
            var rem = Version;
            for (var i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
            var b = (Version << 12) | rem;
            for (var i = 0; i < 18; i++)
            {
                var bit = ((b >> i) & 1) != 0;
                var a = Size - 11 + i % 3;
                var c = i / 3;
                Set(a, c, bit);
                Set(c, a, bit);
            }
        }
    }

    private void Finder(int x, int y)
    {
        for (var dy = -4; dy <= 4; dy++)
        for (var dx = -4; dx <= 4; dx++)
        {
            var d = Math.Max(Math.Abs(dx), Math.Abs(dy));
            int xx = x + dx, yy = y + dy;
            if (xx >= 0 && xx < Size && yy >= 0 && yy < Size) Set(xx, yy, d != 2 && d != 4);
        }
    }

    public List<int> AlignmentPositions()
    {
        var r = new List<int>();
        if (Version == 1) return r;
        var n = Version / 7 + 2;
        var step = (Version * 8 + n * 3 + 5) / (n * 4 - 4) * 2;
        for (var p = Size - 7; r.Count < n - 1; p -= step) r.Insert(0, p);
        r.Insert(0, 6);
        return r;
    }

    private void DrawFormatBits(int mask)
    {
        var data = (0 << 3) | mask; // 纠错等级 M 的格式位是 00
        var rem = data;
        for (var i = 0; i < 10; i++) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        var bits = ((data << 10) | rem) ^ 0x5412;
        bool B(int i) => ((bits >> i) & 1) != 0;
        for (var i = 0; i <= 5; i++) Set(8, i, B(i));
        Set(8, 7, B(6));
        Set(8, 8, B(7));
        Set(7, 8, B(8));
        for (var i = 9; i < 15; i++) Set(14 - i, 8, B(i));
        for (var i = 0; i < 8; i++) Set(Size - 1 - i, 8, B(i));
        for (var i = 8; i < 15; i++) Set(8, Size - 15 + i, B(i));
        Set(8, Size - 8, true);
    }

    private byte[] AddEcc(byte[] data)
    {
        var numBlocks = BlocksM[Version];
        var eccLen = EccPerBlockM[Version];
        var raw = RawDataModules(Version) / 8;
        var numShort = numBlocks - raw % numBlocks;
        var shortLen = raw / numBlocks;
        var div = RsDivisor(eccLen);
        var blocks = new List<byte[]>();
        for (int i = 0, k = 0; i < numBlocks; i++)
        {
            var len = shortLen - eccLen + (i < numShort ? 0 : 1);
            var dat = new byte[len];
            Array.Copy(data, k, dat, 0, len);
            k += len;
            var ecc = RsRemainder(dat, div);
            var block = new byte[shortLen + 1];
            Array.Copy(dat, block, len);
            Array.Copy(ecc, 0, block, block.Length - eccLen, eccLen);
            blocks.Add(block);
        }
        var result = new List<byte>();
        for (var i = 0; i < blocks[0].Length; i++)
        for (var j = 0; j < blocks.Count; j++)
            if (i != shortLen - eccLen || j >= numShort) result.Add(blocks[j][i]);
        return result.ToArray();
    }

    private static byte[] RsDivisor(int degree)
    {
        var r = new byte[degree];
        r[degree - 1] = 1;
        var root = 1;
        for (var i = 0; i < degree; i++)
        {
            for (var j = 0; j < r.Length; j++)
            {
                r[j] = GfMul(r[j], (byte)root);
                if (j + 1 < r.Length) r[j] ^= r[j + 1];
            }
            root = GfMul((byte)root, 0x02);
        }
        return r;
    }

    private static byte[] RsRemainder(byte[] data, byte[] div)
    {
        var r = new byte[div.Length];
        foreach (var b in data)
        {
            var f = (byte)(b ^ r[0]);
            Array.Copy(r, 1, r, 0, r.Length - 1);
            r[r.Length - 1] = 0;
            for (var i = 0; i < r.Length; i++) r[i] ^= GfMul(div[i], f);
        }
        return r;
    }

    private static byte GfMul(byte x, byte y)
    {
        var z = 0;
        for (var i = 7; i >= 0; i--)
        {
            z = (z << 1) ^ ((z >> 7) * 0x11D);
            z ^= ((y >> i) & 1) * x;
        }
        return (byte)z;
    }

    private void DrawCodewords(byte[] data)
    {
        var i = 0;
        for (var right = Size - 1; right >= 1; right -= 2)
        {
            if (right == 6) right = 5;
            for (var vert = 0; vert < Size; vert++)
            for (var j = 0; j < 2; j++)
            {
                var x = right - j;
                var upward = ((right + 1) & 2) == 0;
                var y = upward ? Size - 1 - vert : vert;
                if (!isFunction[y, x] && i < data.Length * 8)
                {
                    modules[y, x] = ((data[i >> 3] >> (7 - (i & 7))) & 1) != 0;
                    i++;
                }
            }
        }
    }

    private void ApplyMask(int mask)
    {
        for (var y = 0; y < Size; y++)
        for (var x = 0; x < Size; x++)
        {
            var inv = mask switch
            {
                0 => (x + y) % 2 == 0,
                1 => y % 2 == 0,
                2 => x % 3 == 0,
                3 => (x + y) % 3 == 0,
                4 => (x / 3 + y / 2) % 2 == 0,
                5 => x * y % 2 + x * y % 3 == 0,
                6 => (x * y % 2 + x * y % 3) % 2 == 0,
                _ => ((x + y) % 2 + x * y % 3) % 2 == 0,
            };
            if (inv && !isFunction[y, x]) modules[y, x] = !modules[y, x];
        }
    }

    /// <summary>罚分（规则 1：同色连续 5 个以上；规则 2：2×2 同色块；规则 4：深浅比例）</summary>
    private int Penalty()
    {
        var p = 0;
        for (var a = 0; a < Size; a++)
        {
            int runRow = 1, runCol = 1;
            for (var b = 1; b < Size; b++)
            {
                if (modules[a, b] == modules[a, b - 1]) { runRow++; if (runRow == 5) p += 3; else if (runRow > 5) p++; }
                else runRow = 1;
                if (modules[b, a] == modules[b - 1, a]) { runCol++; if (runCol == 5) p += 3; else if (runCol > 5) p++; }
                else runCol = 1;
            }
        }
        for (var y = 0; y < Size - 1; y++)
        for (var x = 0; x < Size - 1; x++)
        {
            var c = modules[y, x];
            if (c == modules[y, x + 1] && c == modules[y + 1, x] && c == modules[y + 1, x + 1]) p += 3;
        }
        var dark = 0;
        foreach (var m in modules) if (m) dark++;
        var total = Size * Size;
        var k = (Math.Abs(dark * 20 - total * 10) + total - 1) / total - 1;
        p += Math.Max(0, k) * 10;
        return p;
    }
}
