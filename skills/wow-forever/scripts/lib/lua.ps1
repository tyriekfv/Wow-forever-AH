# lua.ps1 - compiled C# helpers: Read-LuaSavedVar (SavedVariables parser), [WfLua]::ParseLines (one-entry-per-line Lua data,
# QuestieDB), [WfTsm]::Read (the TSM desktop app's price file), [WfCsv]::Rows (history CSV reader) and [WfCsv]::Table (quoted CSV, the wago.tools DB2 exports).
# Dot-sourced by common.ps1. ASCII only. All classes are in one Add-Type, so the compiler starts once per process.

# ---------- Lua SavedVariables parser (compiled C#; ~100x faster than a char-by-char PowerShell loop) ----------
# Tables become case-insensitive OrderedDictionary (like [ordered]@{}) with string keys; array parts get
# keys "1","2",...; numbers are [double], plus strings, booleans and $null.
if (-not ('WfLua' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Text; using System.Globalization; using System.Collections.Specialized;
public static class WfLua {
    public static object ParseVar(string s, string name) {
        var m = System.Text.RegularExpressions.Regex.Match(s, "(?m)^\\s*" + System.Text.RegularExpressions.Regex.Escape(name) + "\\s*=\\s*");
        if (!m.Success) return null;
        int i = m.Index + m.Length; return Val(s, ref i);
    }
    // Data files with one entry per line, "[id] = { ... }," (QuestieDB): parses only the lines whose id is a key of
    // wanted (null = every line). Returns id (string) -> parsed value; a line that does not parse is skipped.
    public static System.Collections.Generic.Dictionary<string, object> ParseLines(string path, System.Collections.IDictionary wanted) {
        var res = new System.Collections.Generic.Dictionary<string, object>();
        foreach (var line in System.IO.File.ReadLines(path)) {
            if (line.Length < 4 || line[0] != '[') continue;
            int e = line.IndexOf(']'); if (e < 2) continue;
            string id = line.Substring(1, e - 1);
            if (wanted != null && !wanted.Contains(id)) continue;
            int i = line.IndexOf('=', e); if (i < 0) continue; i++;
            try { res[id] = Val(line, ref i); } catch (FormatException) { } catch (IndexOutOfRangeException) { } catch (ArgumentOutOfRangeException) { }
        }
        return res;
    }
    static void Ws(string s, ref int i) {
        while (i < s.Length) {
            char c = s[i];
            if (char.IsWhiteSpace(c) || c == ',' || c == ';') i++;
            else if (c == '-' && i + 1 < s.Length && s[i + 1] == '-') { while (i < s.Length && s[i] != '\n') i++; }
            else break;
        }
    }
    static string Str(string s, ref int i) {
        char q = s[i++]; var sb = new StringBuilder();
        while (i < s.Length) {
            char c = s[i];
            if (c == q) { i++; break; }
            if (c != '\\') { sb.Append(c); i++; continue; }
            char n = s[i + 1]; i += 2;
            switch (n) {
                case 'n': sb.Append('\n'); break;
                case 't': sb.Append('\t'); break;
                case 'r': sb.Append('\r'); break;
                case '\n': sb.Append('\n'); break;
                case '\r': if (i < s.Length && s[i] == '\n') i++; sb.Append('\n'); break;   // CRLF after a backslash = one newline, as in Lua
                default:
                    if (char.IsDigit(n)) {   // \ddd decimal byte
                        int v = n - '0', k = 1;
                        while (k < 3 && i < s.Length && char.IsDigit(s[i])) { v = v * 10 + (s[i] - '0'); i++; k++; }
                        sb.Append((char)v);
                    } else sb.Append(n);
                    break;
            }
        }
        return sb.ToString();
    }
    static object Val(string s, ref int i) {
        Ws(s, ref i);
        if (i >= s.Length) throw new FormatException("unexpected end of file");
        char c = s[i];
        if (c == '{') return Table(s, ref i);
        if (c == '"' || c == '\'') return Str(s, ref i);
        int st = i;
        while (i < s.Length && (char.IsLetterOrDigit(s[i]) || s[i] == '.' || s[i] == '-' || s[i] == '+')) i++;
        string w = s.Substring(st, i - st);
        if (w == "true") return true; if (w == "false") return false; if (w == "nil") return null;
        double d;
        if (w.Length > 0 && double.TryParse(w, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) return d;
        throw new FormatException("bad Lua value '" + w + "' at offset " + st);
    }
    static OrderedDictionary Table(string s, ref int i) {
        i++; var t = new OrderedDictionary(StringComparer.OrdinalIgnoreCase); int arr = 1;
        while (true) {
            Ws(s, ref i);
            if (i >= s.Length) throw new FormatException("unclosed table");
            char c = s[i];
            if (c == '}') { i++; return t; }
            if (c == '[') {
                i++; Ws(s, ref i);
                object k = Val(s, ref i);
                string key = k is double ? ((long)Math.Round((double)k)).ToString(CultureInfo.InvariantCulture) : Convert.ToString(k, CultureInfo.InvariantCulture);
                Ws(s, ref i); i++;   // ']'
                Ws(s, ref i); i++;   // '='
                t[key] = Val(s, ref i);
            } else {
                t[arr.ToString(CultureInfo.InvariantCulture)] = Val(s, ref i); arr++;
            }
        }
    }
}
// Price tables the TSM desktop app writes for its addon (TradeSkillMaster_AppHelper\AppData.lua), one per line:
//   select(2, ...).LoadData("AUCTIONDB_<table>","<realm or region>",[[return {downloadTime=N,fields={"itemString",...},data={{id,v,v},...}}]])
// Values are base-32 numbers. Columns are found by name; items with bonus ids ("i:1::i2") are left out (scans use plain ids).
public class WfTsmTable {
    public string Tag, Realm; public long Time; public string[] Fields;
    public System.Collections.Generic.Dictionary<string, double[]> Rows = new System.Collections.Generic.Dictionary<string, double[]>();
}
public static class WfTsm {
    static readonly System.Text.RegularExpressions.Regex Head = new System.Text.RegularExpressions.Regex(
        "LoadData\\(\"(AUCTIONDB_\\w+)\",\"([^\"]+)\",\\[\\[return \\{downloadTime=(\\d+),fields=\\{([^}]*)\\},data=\\{");
    static double Num(string s, int a, int b) {
        if (a >= b) throw new FormatException("empty value in the TSM data");
        double v = 0;
        for (int i = a; i < b; i++) { char c = s[i];
            int d = c >= '0' && c <= '9' ? c - '0' : c >= 'A' && c <= 'V' ? c - 'A' + 10 : -1;
            if (d < 0) throw new FormatException("bad value '" + s.Substring(a, b - a) + "' in the TSM data");
            v = v * 32 + d; }
        return v;
    }
    public static System.Collections.Generic.List<WfTsmTable> Read(string path) {
        var res = new System.Collections.Generic.List<WfTsmTable>();
        foreach (var s in System.IO.File.ReadAllLines(path)) {
            var m = Head.Match(s); if (!m.Success) continue;
            var t = new WfTsmTable { Tag = m.Groups[1].Value, Realm = m.Groups[2].Value, Time = long.Parse(m.Groups[3].Value, CultureInfo.InvariantCulture) };
            var f = m.Groups[4].Value.Replace("\"", "").Split(',');
            if (f[0] != "itemString") throw new FormatException(t.Tag + ": the first field is not itemString");
            t.Fields = new string[f.Length - 1]; Array.Copy(f, 1, t.Fields, 0, t.Fields.Length);
            int i = m.Index + m.Length;
            while (i < s.Length && s[i] != '}') {
                if (s[i] == ',') { i++; continue; }
                int e = s.IndexOf('}', i); if (s[i] != '{' || e < 0) throw new FormatException(t.Tag + ": unexpected row format");
                int c = s.IndexOf(',', i); if (c < 0 || c > e) throw new FormatException(t.Tag + ": a row without values");
                if (char.IsDigit(s[i + 1])) {
                    var v = new double[t.Fields.Length]; int a = c + 1;
                    for (int k = 0; k < v.Length; k++) {
                        int b = k == v.Length - 1 ? e : s.IndexOf(',', a);
                        if (b < 0 || b > e) throw new FormatException(t.Tag + ": a row with too few values");
                        v[k] = Num(s, a, b); a = b + 1; }
                    t.Rows[s.Substring(i + 1, c - i - 1)] = v;
                }
                i = e + 1;
            }
            res.Add(t);
        }
        return res;
    }
    // id -> field -> value (zeros left out: TSM treats 0 as "no value"), from the given tables
    public static System.Collections.Generic.Dictionary<string, System.Collections.Generic.Dictionary<string, double>> Values(System.Collections.Generic.IEnumerable<WfTsmTable> tables) {
        var res = new System.Collections.Generic.Dictionary<string, System.Collections.Generic.Dictionary<string, double>>();
        foreach (var t in tables) foreach (var r in t.Rows) {
            System.Collections.Generic.Dictionary<string, double> d;
            if (!res.TryGetValue(r.Key, out d)) { d = new System.Collections.Generic.Dictionary<string, double>(); res[r.Key] = d; }
            for (int k = 0; k < t.Fields.Length; k++) if (r.Value[k] > 0) d[t.Fields[k]] = r.Value[k];
        }
        return res;
    }
}
// Fast reader for the history CSVs ("time,item,..." lines grouped by snapshot time): a PowerShell loop over
// these files costs seconds. Returns the split rows whose time is within [from, to] and whose item is a key
// of ids (null = every item); every snapshot time in range is added to times (may be null) as a long key.
public static class WfCsv {
    public static System.Collections.Generic.List<string[]> Rows(string path, System.Collections.IDictionary ids, long from, long to, System.Collections.IDictionary times) {
        var res = new System.Collections.Generic.List<string[]>();
        string prev = null; bool inWin = false;
        foreach (var line in System.IO.File.ReadLines(path)) {
            int c1 = line.IndexOf(',');
            if (c1 < 1 || line[0] < '0' || line[0] > '9') continue;
            if (prev == null || string.CompareOrdinal(line, 0, prev, 0, c1 + 1) != 0) {
                prev = line.Substring(0, c1 + 1);
                long t = long.Parse(line.Substring(0, c1), CultureInfo.InvariantCulture);
                inWin = t >= from && t <= to;
                if (inWin && times != null) times[t] = true;
            }
            if (!inWin) continue;
            int c2 = line.IndexOf(',', c1 + 1); if (c2 < 0) continue;
            if (ids != null && !ids.Contains(line.Substring(c1 + 1, c2 - c1 - 1))) continue;
            res.Add(line.Split(','));
        }
        return res;
    }
    // A real CSV reader (RFC 4180: quoted fields may hold commas, quotes ("") and line breaks), for the wago.tools
    // DB2 exports. Returns the header-named columns of every row, in the order asked; throws when a column is missing
    // (the table layout changed: the message names it).
    public static System.Collections.Generic.List<string[]> Table(string path, string[] cols) {
        var res = new System.Collections.Generic.List<string[]>();
        using (var r = new System.IO.StreamReader(path, Encoding.UTF8)) {
            var row = new System.Collections.Generic.List<string>(); var f = new StringBuilder();
            int[] map = null; bool q = false; int c;
            while (true) {
                c = r.Read();
                if (q) {
                    if (c == -1) throw new FormatException("unclosed quote in " + path);
                    if (c == '"') { if (r.Peek() == '"') { r.Read(); f.Append('"'); } else q = false; }
                    else f.Append((char)c);
                    continue;
                }
                if (c == '"') { q = true; continue; }
                if (c == ',') { row.Add(f.ToString()); f.Clear(); continue; }
                if (c == '\r') continue;
                if (c == '\n' || c == -1) {
                    if (c == -1 && row.Count == 0 && f.Length == 0) break;
                    row.Add(f.ToString()); f.Clear();
                    if (map == null) {
                        map = new int[cols.Length];
                        for (int k = 0; k < cols.Length; k++) {
                            map[k] = row.IndexOf(cols[k]);
                            if (map[k] < 0) throw new FormatException(System.IO.Path.GetFileName(path) + " has no column " + cols[k]);
                        }
                    } else if (row.Count > 1) {
                        var o = new string[cols.Length];
                        for (int k = 0; k < cols.Length; k++) o[k] = map[k] < row.Count ? row[map[k]] : "";
                        res.Add(o);
                    }
                    row.Clear();
                    if (c == -1) break;
                    continue;
                }
                f.Append((char)c);
            }
        }
        return res;
    }
}
'@
}
# Parses one global (e.g. CraftAdvisorDB) out of a SavedVariables file; $null if it isn't there.
function Read-LuaSavedVar([string]$Path, [string]$Name) { [WfLua]::ParseVar([IO.File]::ReadAllText($Path), $Name) }
