using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public sealed class TsEitProgram
{
    private string title;
    private string description;
    private DateTime startLocal;
    private bool hasStart;

    public string Title { get { return title; } set { title = value; } }
    public string Description { get { return description; } set { description = value; } }
    public DateTime StartLocal { get { return startLocal; } set { startLocal = value; } }
    public bool HasStart { get { return hasStart; } set { hasStart = value; } }
}

public static class TsEitReader
{
    private const int PacketSize = 188;
    private const int ScanBytes = 8 * 1024 * 1024;

    private sealed class State
    {
        public DateTime Target;
        public bool HasTarget;
        public double BestScore = Double.MaxValue;
        public TsEitProgram Best;
    }

    public static TsEitProgram Read(string path, DateTime targetLocal, bool hasTarget)
    {
        try
        {
            using (FileStream stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                int length = (int)Math.Min((long)ScanBytes, stream.Length);
                if (length < PacketSize * 20) return null;
                byte[] data = new byte[length];
                int read = 0;
                while (read < length)
                {
                    int n = stream.Read(data, read, length - read);
                    if (n <= 0) break;
                    read += n;
                }
                State state = new State();
                state.Target = targetLocal;
                state.HasTarget = hasTarget;
                ParsePackets(data, read, state);
                return state.Best;
            }
        }
        catch { return null; }
    }

    private static void ParsePackets(byte[] data, int length, State state)
    {
        List<byte> section = new List<byte>(4096);
        int offset = FindSync(data, 0, length);
        while (offset >= 0 && offset + PacketSize <= length)
        {
            if (data[offset] != 0x47) { offset = FindSync(data, offset + 1, length); continue; }
            int b1 = data[offset + 1];
            int pid = ((b1 & 0x1f) << 8) | data[offset + 2];
            if (pid != 0x0012) { offset += PacketSize; continue; }

            int afc = (data[offset + 3] >> 4) & 0x03;
            if (afc == 0 || afc == 2) { offset += PacketSize; continue; }
            int payload = offset + 4;
            if (afc == 3)
            {
                int adaptLen = data[payload];
                payload += 1 + adaptLen;
            }
            if (payload >= offset + PacketSize) { offset += PacketSize; continue; }

            bool start = (b1 & 0x40) != 0;
            int end = offset + PacketSize;
            if (start)
            {
                int pointer = data[payload++];
                int newStart = payload + pointer;
                if (newStart > end) { section.Clear(); offset += PacketSize; continue; }
                if (section.Count > 0 && pointer > 0)
                {
                    Append(section, data, payload, pointer);
                    ConsumeSections(section, state);
                }
                if (section.Count > 0) section.Clear();
                Append(section, data, newStart, end - newStart);
                ConsumeSections(section, state);
            }
            else if (section.Count > 0)
            {
                Append(section, data, payload, end - payload);
                ConsumeSections(section, state);
            }
            offset += PacketSize;
        }
    }

    private static int FindSync(byte[] data, int from, int length)
    {
        for (int i = from; i < length; i++)
            if (data[i] == 0x47 && (i + PacketSize >= length || data[i + PacketSize] == 0x47)) return i;
        return -1;
    }

    private static void Append(List<byte> target, byte[] data, int offset, int count)
    {
        for (int i = 0; i < count; i++) target.Add(data[offset + i]);
    }

    private static void ConsumeSections(List<byte> data, State state)
    {
        while (data.Count >= 3)
        {
            if (data[0] == 0xff) { data.Clear(); return; }
            int table = data[0];
            int size = 3 + (((data[1] & 0x0f) << 8) | data[2]);
            if (size < 3 || size > 4096) { data.RemoveAt(0); continue; }
            if (data.Count < size) return;
            if (table == 0x4e || (table >= 0x50 && table <= 0x5f))
            {
                byte[] section = data.GetRange(0, size).ToArray();
                ParseEitSection(section, state);
            }
            data.RemoveRange(0, size);
        }
    }

    private static void ParseEitSection(byte[] s, State state)
    {
        if (s.Length < 18 || (s[1] & 0x80) == 0) return;
        int sectionEnd = s.Length - 4; // CRC_32
        int p = 14;
        while (p + 12 <= sectionEnd)
        {
            int mjd = (s[p + 2] << 8) | s[p + 3];
            int hour = Bcd(s[p + 4]), minute = Bcd(s[p + 5]), second = Bcd(s[p + 6]);
            int descLength = ((s[p + 10] & 0x0f) << 8) | s[p + 11];
            int descStart = p + 12;
            int eventEnd = descStart + descLength;
            if (eventEnd > sectionEnd || eventEnd < descStart) break;

            string title = null, description = null;
            int d = descStart;
            while (d + 2 <= eventEnd)
            {
                int tag = s[d], len = s[d + 1], body = d + 2, next = body + len;
                if (next > eventEnd) break;
                if (tag == 0x4d && len >= 5)
                {
                    int nameLen = s[body + 3];
                    if (body + 4 + nameLen < next)
                    {
                        byte[] titleBytes = new byte[nameLen];
                        Buffer.BlockCopy(s, body + 4, titleBytes, 0, nameLen);
                        title = DecodeArib(titleBytes);
                        int textLenPos = body + 4 + nameLen;
                        int textLen = s[textLenPos];
                        if (textLenPos + 1 + textLen <= next)
                        {
                            byte[] textBytes = new byte[textLen];
                            Buffer.BlockCopy(s, textLenPos + 1, textBytes, 0, textLen);
                            description = DecodeArib(textBytes);
                        }
                    }
                }
                d = next;
            }
            if (!String.IsNullOrEmpty(title))
            {
                TsEitProgram item = new TsEitProgram();
                item.Title = Clean(title);
                item.Description = Clean(description ?? String.Empty);
                item.HasStart = (mjd != 0xffff && hour >= 0 && minute >= 0 && second >= 0);
                if (item.HasStart)
                {
                    try { item.StartLocal = new DateTime(1858, 11, 17).AddDays(mjd).AddHours(hour + 9).AddMinutes(minute).AddSeconds(second); }
                    catch { item.HasStart = false; }
                }
                double score = Double.MaxValue;
                if (item.HasStart && state.HasTarget) score = Math.Abs((item.StartLocal - state.Target).TotalMinutes);
                else if (item.HasStart) score = item.StartLocal.Ticks / 1000000000000.0;
                if (state.Best == null || score < state.BestScore)
                {
                    state.Best = item;
                    state.BestScore = score;
                }
            }
            p = eventEnd;
        }
    }

    private static int Bcd(byte value)
    {
        int hi = (value >> 4) & 0x0f, lo = value & 0x0f;
        if (hi > 9 || lo > 9) return -1;
        return hi * 10 + lo;
    }

    private enum SetKind { Kanji, Alnum, Hiragana, Katakana, JisKatakana, Other }

    private static string DecodeArib(byte[] bytes)
    {
        StringBuilder output = new StringBuilder();
        SetKind[] g = new SetKind[] { SetKind.Kanji, SetKind.Alnum, SetKind.Hiragana, SetKind.Katakana };
        int gl = 0, gr = 2, singleShift = -1;
        bool halfSize = false;
        for (int i = 0; i < bytes.Length; i++)
        {
            int b = bytes[i];
            if (b == 0x1b) { ReadEscape(bytes, ref i, g, ref gl, ref gr); continue; }
            if (b == 0x0e) { gl = 1; continue; }
            if (b == 0x0f) { gl = 0; continue; }
            if (b == 0x19) { singleShift = 2; continue; }
            if (b == 0x1d) { singleShift = 3; continue; }
            if (b == 0x89) { halfSize = true; continue; }
            if (b == 0x8a) { halfSize = false; continue; }
            if (b == 0x20 || b == 0xa0) { output.Append(' '); continue; }
            if (b < 0x20 || (b >= 0x80 && b <= 0x9f)) continue;

            bool fromRight = b >= 0xa1;
            int code = fromRight ? b & 0x7f : b;
            int setIndex = singleShift >= 0 ? singleShift : (fromRight ? gr : gl);
            singleShift = -1;
            SetKind kind = g[setIndex];
            if (code < 0x21 || code > 0x7e) continue;
            if (kind == SetKind.Kanji)
            {
                if (i + 1 >= bytes.Length) break;
                int next = bytes[++i];
                if (fromRight) next &= 0x7f;
                if (next < 0x21 || next > 0x7e) continue;
                output.Append(JisToUnicode(code, next));
            }
            else if (kind == SetKind.Hiragana) output.Append(JisToUnicode(0x24, code));
            else if (kind == SetKind.Katakana) output.Append(JisToUnicode(0x25, code));
            else if (kind == SetKind.JisKatakana) output.Append((char)(0xff61 + Math.Min(0x5f, code - 0x21)));
            else if (kind == SetKind.Alnum)
            {
                char ch = (char)code;
                if (!halfSize && ch >= '!' && ch <= '~')
                {
                    if (ch == '!') output.Append('！');
                    else if (ch == ' ') output.Append('　');
                    else output.Append(ch);
                }
                else output.Append(ch);
            }
        }
        return output.ToString();
    }

    private static void ReadEscape(byte[] b, ref int i, SetKind[] g, ref int gl, ref int gr)
    {
        if (i + 1 >= b.Length) return;
        int n = b[++i];
        if (n == 'n') { gl = 2; return; }
        if (n == 'o') { gl = 3; return; }
        if (n == '~') { gr = 1; return; }
        if (n == '}') { gr = 2; return; }
        if (n == '|') { gr = 3; return; }
        if (n == '^') { gl = 2; return; }
        if (n == '_') { gl = 3; return; }
        int group = 0;
        if (n == '(') group = 0;
        else if (n == ')') group = 1;
        else if (n == '*') group = 2;
        else if (n == '+') group = 3;
        else if (n == '$')
        {
            SetKind kind = SetKind.Kanji;
            if (i + 1 < b.Length && (b[i + 1] == '(' || b[i + 1] == ')' || b[i + 1] == '*' || b[i + 1] == '+'))
            {
                int gbyte = b[++i];
                group = gbyte == '(' ? 0 : gbyte == ')' ? 1 : gbyte == '*' ? 2 : 3;
                if (i + 1 < b.Length) i++;
            }
            else if (i + 1 < b.Length) i++;
            g[group] = kind;
            return;
        }
        else return;
        if (i + 1 >= b.Length) return;
        int final = b[++i];
        if (final == 'B' || final == 'J') g[group] = SetKind.Alnum;
        else if (final == 'I') g[group] = SetKind.JisKatakana;
        else if (final == 'H') g[group] = SetKind.Hiragana;
        else if (final == '0') g[group] = SetKind.JisKatakana;
        else g[group] = SetKind.Other;
    }

    private static string JisToUnicode(int row, int cell)
    {
        int rowOffset = row - 0x21;
        if (rowOffset < 0 || rowOffset > 93 || cell < 0x21 || cell > 0x7e) return "";
        int lead = (rowOffset >> 1) + 0x81;
        if (lead > 0x9f) lead += 0x40;
        int trail;
        if ((rowOffset & 1) != 0) trail = cell + 0x7e;
        else trail = cell + (cell < 0x60 ? 0x1f : 0x20);
        try { return Encoding.GetEncoding(932).GetString(new byte[] { (byte)lead, (byte)trail }); }
        catch { return ""; }
    }

    private static string Clean(string text)
    {
        if (text == null) return String.Empty;
        return text.Replace('\0', ' ').Replace('\r', ' ').Replace('\n', ' ').Trim();
    }
}
