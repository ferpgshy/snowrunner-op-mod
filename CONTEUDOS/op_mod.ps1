<#
SnowRunner OP Mod - gerador e atualizador automatico do initial.pak (v6.3.1)

O initial.pak OP e gerado a partir do initial.pak original do PROPRIO jogo
instalado. Por isso funciona em qualquer versao do SnowRunner: quando a Steam
atualiza o jogo, o modo Auto percebe o pak novo e gera o OP de novo.

A logica OP e a mesma do build_winrar_v6.py (motores, cambios, guincho,
suspensoes, pneus, DiffLock, snorkel, escalas de roda e textos), portada para
C# e verificada arquivo a arquivo contra a versao Python.

Modos:
  Instalar   instala o initial.pak OP, injeta os mods do mod.io e prepara a
             atualizacao automatica (opcao de inicializacao da Steam)
  Auto       gera e instala o initial.pak OP so se o jogo mudou; sem perguntas.
             E o que roda antes do jogo abrir quando a opcao da Steam esta ativa
  Gerar      grava um initial.pak OP em -Saida (padrao: ao lado deste script),
             a partir de -Vanilla (padrao: o pak original do jogo ou o backup)
  Restaurar  devolve o initial.pak original a partir do backup
  Status     mostra a versao do jogo, o estado do pak e o backup
#>
[CmdletBinding()]
param(
    [ValidateSet('Instalar', 'Auto', 'Gerar', 'Restaurar', 'Status')]
    [string]$Modo = 'Instalar',
    [string]$Vanilla,
    [string]$Saida,
    [string]$Cliente,
    [string]$BuildId,
    [string]$Dados,
    [string]$Steam,
    [string]$Exe,
    [switch]$Silencioso,
    [switch]$SemMods,
    [switch]$SemAuto,
    [switch]$Sim
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$VERSAO = '6.3.1'
$APPID = '1465360'
if (-not $Dados) { $Dados = Join-Path $env:LOCALAPPDATA 'SnowRunnerOPMod' }
# tira o "\." do fim (o iniciar.cmd passa "%~dp0."), para os caminhos dos backups serem sempre iguais
try { $Dados = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Dados)).TrimEnd('\') } catch { }
$ARQ_ESTADO = Join-Path $Dados 'estado.json'
$PASTA_BACKUP = Join-Path $Dados 'backup'
$ARQ_LOG = Join-Path $Dados 'atualizador.log'
$SCRIPT_DIR = $PSScriptRoot

# ============================================================================
# Nucleo em C#: leitura/escrita de zip preservando a estrutura do pak original
# e a logica OP do build_winrar_v6.py
# ============================================================================
$CODIGO_CS = @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;

namespace SnowRunnerOpMod
{
    public static class Crc32
    {
        static readonly uint[] Table = MakeTable();
        static uint[] MakeTable()
        {
            uint[] t = new uint[256];
            for (uint i = 0; i < 256; i++)
            {
                uint c = i;
                for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
                t[i] = c;
            }
            return t;
        }
        public static uint Compute(byte[] data)
        {
            uint c = 0xFFFFFFFFu;
            for (int i = 0; i < data.Length; i++) c = Table[(c ^ data[i]) & 0xFF] ^ (c >> 8);
            return c ^ 0xFFFFFFFFu;
        }
    }

    // Semantica de float do Python: float(), round(x, n) e str(x)
    public static class Py
    {
        static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        public static double Float(string s)
        {
            double v;
            if (!double.TryParse(s.Trim(), NumberStyles.Float, Inv, out v))
                throw new FormatException("numero invalido: " + s);
            return v;
        }

        // round(x, n) do Python (n de 0 a 3): usa o valor binario exato e empate vai para o par
        public static double Round(double x, int n)
        {
            if (n < 0 || n > 3) throw new ArgumentOutOfRangeException("n");
            if (double.IsNaN(x) || double.IsInfinity(x) || x == 0.0) return x;
            long bits = BitConverter.DoubleToInt64Bits(x);
            bool neg = bits < 0;
            int expField = (int)((bits >> 52) & 0x7FF);
            ulong frac = (ulong)bits & 0xFFFFFFFFFFFFFUL;
            ulong m; int e;
            if (expField == 0) { m = frac; e = -1074; } else { m = frac | (1UL << 52); e = expField - 1075; }
            if (e >= 0) return x;
            ulong pow10 = 1;
            for (int i = 0; i < n; i++) pow10 *= 10;
            ulong num = m * pow10;
            int s = -e;
            ulong q;
            if (s >= 64) q = 0;
            else
            {
                q = num >> s;
                ulong r = num - (q << s);
                ulong half = 1UL << (s - 1);
                if (r > half || (r == half && (q & 1UL) == 1UL)) q += 1;
            }
            string digits = q.ToString(Inv);
            string str;
            if (n == 0) str = digits;
            else
            {
                if (digits.Length <= n) digits = new string('0', n - digits.Length + 1) + digits;
                str = digits.Substring(0, digits.Length - n) + "." + digits.Substring(digits.Length - n);
            }
            double res = double.Parse(str, NumberStyles.Float, Inv);
            return neg ? -res : res;
        }

        // str(x) / repr(x) do Python: menor texto que volta ao mesmo double
        public static string Repr(double x)
        {
            if (double.IsNaN(x)) return "nan";
            if (double.IsInfinity(x)) return x > 0 ? "inf" : "-inf";
            if (x == 0.0) return (1.0 / x) < 0 ? "-0.0" : "0.0";
            string s = null;
            for (int p = 1; p <= 15 && s == null; p++)
            {
                string t = x.ToString("E" + (p - 1).ToString(Inv), Inv);
                if (double.Parse(t, NumberStyles.Float, Inv) == x) s = t;
            }
            if (s == null) s = x.ToString("G17", Inv);
            bool neg = false;
            if (s[0] == '-') { neg = true; s = s.Substring(1); }
            int exp = 0;
            int ePos = s.IndexOfAny(new char[] { 'E', 'e' });
            if (ePos >= 0)
            {
                exp = int.Parse(s.Substring(ePos + 1), NumberStyles.AllowLeadingSign, Inv);
                s = s.Substring(0, ePos);
            }
            int dot = s.IndexOf('.');
            string ip = dot >= 0 ? s.Substring(0, dot) : s;
            string fp = dot >= 0 ? s.Substring(dot + 1) : "";
            string digits = ip + fp;
            int decpt = ip.Length + exp;
            int lead = 0;
            while (lead < digits.Length - 1 && digits[lead] == '0') lead++;
            digits = digits.Substring(lead);
            decpt -= lead;
            digits = digits.TrimEnd('0');
            if (digits.Length == 0) digits = "0";
            string r;
            if (decpt > -4 && decpt <= 16)
            {
                if (decpt <= 0) r = "0." + new string('0', -decpt) + digits;
                else if (decpt >= digits.Length) r = digits + new string('0', decpt - digits.Length) + ".0";
                else r = digits.Substring(0, decpt) + "." + digits.Substring(decpt);
            }
            else
            {
                r = digits.Substring(0, 1) + (digits.Length > 1 ? "." + digits.Substring(1) : "");
                int e2 = decpt - 1;
                r += "e" + (e2 < 0 ? "-" : "+") + Math.Abs(e2).ToString("00", Inv);
            }
            return neg ? "-" + r : r;
        }

        // os.path.basename / splitext do Windows (ntpath)
        public static string Basename(string p)
        {
            int i = p.Length;
            while (i > 0 && p[i - 1] != '/' && p[i - 1] != '\\') i--;
            return p.Substring(i);
        }

        public static string Stem(string name)
        {
            int dot = name.LastIndexOf('.');
            int sep = Math.Max(name.LastIndexOf('/'), name.LastIndexOf('\\'));
            if (dot > sep)
            {
                for (int i = sep + 1; i < dot; i++)
                    if (name[i] != '.') return name.Substring(0, dot);
            }
            return name;
        }
    }

    public sealed class ZEntry
    {
        public ushort MadeBy, Need, Flag, Method, MTime, MDate, DiskStart, IAttr;
        public uint Crc, CSize, USize, EAttr, LocalOffset;
        public byte[] Name, Extra, Comment;
        public ushort LNeed, LFlag, LMTime, LMDate;
        public byte[] LName, LExtra;
        public long DataStart;
        public string Path;
    }

    // Zip simples (sem zip64, sem criptografia, sem data descriptor), como o pak do jogo
    public sealed class ZArchive
    {
        public byte[] Data;
        public List<ZEntry> Entries = new List<ZEntry>();
        public ushort Disk, CdDisk;
        public byte[] Comment;
        public byte[] Tail = new byte[0];   // bytes depois do EOCD (o pak do jogo completa ate multiplo de 4096)

        public static ZArchive Load(string path)
        {
            ZArchive z = new ZArchive();
            z.Data = File.ReadAllBytes(path);
            z.Parse();
            return z;
        }

        static ushort U16(byte[] b, long o) { return (ushort)(b[o] | (b[o + 1] << 8)); }
        static uint U32(byte[] b, long o) { return (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)); }
        static byte[] Slice(byte[] b, long o, int n)
        {
            if (o < 0 || n < 0 || o + n > b.Length) throw new InvalidDataException("zip truncado");
            byte[] r = new byte[n];
            Buffer.BlockCopy(b, (int)o, r, 0, n);
            return r;
        }

        void Parse()
        {
            byte[] d = Data;
            long eocd = -1;
            for (long i = d.Length - 22; i >= 0 && i >= d.Length - 22 - 65535; i--)
            {
                if (d[i] == 0x50 && d[i + 1] == 0x4B && d[i + 2] == 0x05 && d[i + 3] == 0x06) { eocd = i; break; }
            }
            if (eocd < 0) throw new InvalidDataException("nao e um zip (EOCD nao encontrado)");
            Disk = U16(d, eocd + 4);
            CdDisk = U16(d, eocd + 6);
            int total = U16(d, eocd + 10);
            uint cdSize = U32(d, eocd + 12);
            uint cdOff = U32(d, eocd + 16);
            int clen = U16(d, eocd + 20);
            if (total == 0xFFFF || cdOff == 0xFFFFFFFF || cdSize == 0xFFFFFFFF) throw new InvalidDataException("zip64 nao suportado");
            Comment = Slice(d, eocd + 22, clen);
            long tailStart = eocd + 22 + clen;
            Tail = Slice(d, tailStart, (int)(d.Length - tailStart));
            Encoding cp437 = Encoding.GetEncoding(437);
            long p = cdOff;
            for (int k = 0; k < total; k++)
            {
                if (U32(d, p) != 0x02014B50) throw new InvalidDataException("diretorio central invalido");
                ZEntry e = new ZEntry();
                e.MadeBy = U16(d, p + 4); e.Need = U16(d, p + 6); e.Flag = U16(d, p + 8); e.Method = U16(d, p + 10);
                e.MTime = U16(d, p + 12); e.MDate = U16(d, p + 14); e.Crc = U32(d, p + 16);
                e.CSize = U32(d, p + 20); e.USize = U32(d, p + 24);
                int nlen = U16(d, p + 28), xlen = U16(d, p + 30), klen = U16(d, p + 32);
                e.DiskStart = U16(d, p + 34); e.IAttr = U16(d, p + 36); e.EAttr = U32(d, p + 38); e.LocalOffset = U32(d, p + 42);
                e.Name = Slice(d, p + 46, nlen);
                e.Extra = Slice(d, p + 46 + nlen, xlen);
                e.Comment = Slice(d, p + 46 + nlen + xlen, klen);
                long lo = e.LocalOffset;
                if (U32(d, lo) != 0x04034B50) throw new InvalidDataException("cabecalho local invalido");
                e.LNeed = U16(d, lo + 4); e.LFlag = U16(d, lo + 6); e.LMTime = U16(d, lo + 10); e.LMDate = U16(d, lo + 12);
                int lnlen = U16(d, lo + 26), lxlen = U16(d, lo + 28);
                e.LName = Slice(d, lo + 30, lnlen);
                e.LExtra = Slice(d, lo + 30 + lnlen, lxlen);
                e.DataStart = lo + 30 + lnlen + lxlen;
                if (((e.Flag | e.LFlag) & 0x08) != 0) throw new InvalidDataException("data descriptor nao suportado");
                if ((e.Flag & 0x01) != 0) throw new InvalidDataException("entrada criptografada");
                if (e.DataStart + e.CSize > d.Length) throw new InvalidDataException("zip truncado");
                string name = ((e.Flag & 0x800) != 0 ? Encoding.UTF8 : cp437).GetString(e.Name);
                e.Path = name.Replace('\\', '/');
                Entries.Add(e);
                p += 46 + nlen + xlen + klen;
            }
        }

        public byte[] Read(ZEntry e)
        {
            byte[] outb;
            if (e.Method == 0) outb = Slice(Data, e.DataStart, (int)e.CSize);
            else if (e.Method == 8)
            {
                using (MemoryStream ms = new MemoryStream(Data, (int)e.DataStart, (int)e.CSize, false))
                using (DeflateStream ds = new DeflateStream(ms, CompressionMode.Decompress))
                using (MemoryStream o = new MemoryStream((int)Math.Max(e.USize, 16)))
                {
                    ds.CopyTo(o);
                    outb = o.ToArray();
                }
            }
            else throw new InvalidDataException("metodo de compressao " + e.Method + " nao suportado: " + e.Path);
            if (outb.Length != e.USize || Crc32.Compute(outb) != e.Crc)
                throw new InvalidDataException("CRC ou tamanho invalido: " + e.Path);
            return outb;
        }

        static void W16(Stream s, int v) { s.WriteByte((byte)(v & 0xFF)); s.WriteByte((byte)((v >> 8) & 0xFF)); }
        static void W32(Stream s, uint v) { W16(s, (int)(v & 0xFFFF)); W16(s, (int)(v >> 16)); }

        static byte[] Deflate(byte[] raw)
        {
            using (MemoryStream ms = new MemoryStream())
            {
                using (DeflateStream ds = new DeflateStream(ms, CompressionLevel.Optimal, true)) ds.Write(raw, 0, raw.Length);
                return ms.ToArray();
            }
        }

        // Grava o zip: entradas sem troca sao copiadas byte a byte; as trocadas mantem
        // nome, metodo, flags, datas e atributos da original
        public void Write(string path, Dictionary<int, byte[]> repl)
        {
            int n = Entries.Count;
            uint[] crc = new uint[n], csz = new uint[n], usz = new uint[n], off = new uint[n];
            using (FileStream f = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                for (int i = 0; i < n; i++)
                {
                    ZEntry e = Entries[i];
                    if (f.Position > uint.MaxValue) throw new InvalidDataException("pak grande demais");
                    off[i] = (uint)f.Position;
                    byte[] raw;
                    if (repl.TryGetValue(i, out raw))
                    {
                        byte[] comp;
                        if (e.Method == 0) comp = raw;
                        else if (e.Method == 8) comp = Deflate(raw);
                        else throw new InvalidDataException("metodo de compressao " + e.Method + " nao suportado: " + e.Path);
                        crc[i] = Crc32.Compute(raw); csz[i] = (uint)comp.Length; usz[i] = (uint)raw.Length;
                        W32(f, 0x04034B50); W16(f, e.LNeed); W16(f, e.LFlag); W16(f, e.Method); W16(f, e.LMTime); W16(f, e.LMDate);
                        W32(f, crc[i]); W32(f, csz[i]); W32(f, usz[i]); W16(f, e.LName.Length); W16(f, e.LExtra.Length);
                        f.Write(e.LName, 0, e.LName.Length);
                        f.Write(e.LExtra, 0, e.LExtra.Length);
                        f.Write(comp, 0, comp.Length);
                    }
                    else
                    {
                        crc[i] = e.Crc; csz[i] = e.CSize; usz[i] = e.USize;
                        f.Write(Data, (int)e.LocalOffset, (int)(e.DataStart - e.LocalOffset + e.CSize));
                    }
                }
                long cdStart = f.Position;
                for (int i = 0; i < n; i++)
                {
                    ZEntry e = Entries[i];
                    W32(f, 0x02014B50); W16(f, e.MadeBy); W16(f, e.Need); W16(f, e.Flag); W16(f, e.Method);
                    W16(f, e.MTime); W16(f, e.MDate); W32(f, crc[i]); W32(f, csz[i]); W32(f, usz[i]);
                    W16(f, e.Name.Length); W16(f, e.Extra.Length); W16(f, e.Comment.Length);
                    W16(f, e.DiskStart); W16(f, e.IAttr); W32(f, e.EAttr); W32(f, off[i]);
                    f.Write(e.Name, 0, e.Name.Length);
                    f.Write(e.Extra, 0, e.Extra.Length);
                    f.Write(e.Comment, 0, e.Comment.Length);
                }
                long cdSize = f.Position - cdStart;
                W32(f, 0x06054B50); W16(f, Disk); W16(f, CdDisk); W16(f, n); W16(f, n);
                W32(f, (uint)cdSize); W32(f, (uint)cdStart); W16(f, Comment.Length);
                f.Write(Comment, 0, Comment.Length);
                // mesmo final do original: se ele completa com zeros ate multiplo de 4096, faz igual
                if (Tail.Length > 0)
                {
                    bool zeros = true;
                    foreach (byte t in Tail) if (t != 0) { zeros = false; break; }
                    if (zeros && Data.Length % 4096 == 0)
                    {
                        int pad = (int)((4096 - f.Position % 4096) % 4096);
                        if (pad > 0) f.Write(new byte[pad], 0, pad);
                    }
                    else f.Write(Tail, 0, Tail.Length);
                }
            }
        }
    }

    // Logica OP: copia fiel de build_winrar_v6.py
    public static class OpLogic
    {
        sealed class EngineStat
        {
            public string Id, Torque, Fuel, Damage, Resp, Tag, Name, Desc;
            public EngineStat(string id, string torque, string fuel, string damage, string resp, string tag, string name, string desc)
            { Id = id; Torque = torque; Fuel = fuel; Damage = damage; Resp = resp; Tag = tag; Name = name; Desc = desc; }
        }
        sealed class GearboxStat
        {
            public string Id; public int Gears; public int MaxVel; public string Damage, Tag, Name, Desc;
            public GearboxStat(string id, int gears, int maxVel, string damage, string tag, string name, string desc)
            { Id = id; Gears = gears; MaxVel = maxVel; Damage = damage; Tag = tag; Name = name; Desc = desc; }
        }
        sealed class SuspStat
        {
            public string H, S, D, Damage, Tag, Name, Desc;
            public SuspStat(string h, string s, string d, string damage, string tag, string name, string desc)
            { H = h; S = s; D = d; Damage = damage; Tag = tag; Name = name; Desc = desc; }
        }

        static readonly EngineStat[] Engines = new EngineStat[] {
            new EngineStat("i6t",   "500000",  "1.0", "60000", "0.18", "I6T",   "I6 Diesel Turbo 700hp",     "6 cilindros em linha, turbo diesel. 700 cavalos. Duravel e economico."),
            new EngineStat("i6bt",  "600000",  "1.2", "65000", "0.20", "I6BT",  "I6 Diesel Biturbo 800hp",   "6 cilindros em linha, biturbo diesel. 800 cavalos. Resposta rapida."),
            new EngineStat("v8t",   "700000",  "1.5", "70000", "0.22", "V8T",   "V8 Diesel Turbo 900hp",     "V8 turbo diesel. 900 cavalos. Torque alto, construcao solida."),
            new EngineStat("v8bt",  "800000",  "1.0", "75000", "0.20", "V8BT",  "V8 Diesel Biturbo 1000hp",  "V8 biturbo diesel. 1000 cavalos. Potencia bruta, baixo consumo."),
            new EngineStat("v12t",  "1200000", "0.8", "85000", "0.18", "V12T",  "V12 Diesel Turbo 1500hp",   "V12 turbo diesel. 1500 cavalos. Forca extrema, consumo controlado."),
            new EngineStat("v16t",  "1600000", "0.5", "90000", "0.15", "V16T",  "V16 Diesel Turbo 2000hp",   "V16 turbo diesel. 2000 cavalos. Industrial, quase indestrutivel."),
            new EngineStat("v20bt", "2500000", "0.3", "99999", "0.12", "V20BT", "V20 Diesel Biturbo 3000hp", "V20 biturbo diesel. 3000 cavalos. O mais potente. Indestrutivel."),
        };
        static readonly GearboxStat[] Gearboxes = new GearboxStat[] {
            new GearboxStat("8a", 8, 25, "99999", "8A", "8 Marchas 45km/h", "~45 km/h. Forca bruta para lama, neve e carga pesada."),
            new GearboxStat("8b", 8, 27, "99999", "8B", "8 Marchas 49km/h", "~49 km/h. Equilibrado para trilha e estrada."),
            new GearboxStat("8c", 8, 29, "99999", "8C", "8 Marchas 52km/h", "~52 km/h. Rapido em estrada e terreno misto."),
            new GearboxStat("8d", 8, 31, "99999", "8D", "8 Marchas 56km/h", "~56 km/h. Velocidade maxima, feito pra estrada."),
        };
        static readonly SuspStat[] Suspensions = new SuspStat[] {
            new SuspStat("0.06", "0.06", "0.28", "5000",  "STOCK_PLUS", "Suspensao STOCK+",    "Lift: 1.5pol. Para rodas originais (33-51pol). Firme e estavel."),
            new SuspStat("0.09", "0.06", "0.32", "8000",  "BAIXA_1",    "Suspensao BAIXA 1",   "Lift: 2.5pol. Para rodas de 35-56pol (1.05x-1.1x). Pouco acima do stock."),
            new SuspStat("0.12", "0.07", "0.36", "12000", "BAIXA_2",    "Suspensao BAIXA 2",   "Lift: 3pol. Para rodas de 40-61pol (1.15x-1.2x). Boa estabilidade."),
            new SuspStat("0.15", "0.07", "0.40", "16000", "MEDIA_1",    "Suspensao MEDIA 1",   "Lift: 4pol. Para rodas de 45-69pol (1.25x-1.35x). Equilibrada."),
            new SuspStat("0.19", "0.08", "0.44", "22000", "MEDIA_2",    "Suspensao MEDIA 2",   "Lift: 5pol. Para rodas de 50-77pol (1.4x-1.5x). Boa folga."),
            new SuspStat("0.23", "0.09", "0.48", "30000", "ALTA_1",     "Suspensao ALTA 1",    "Lift: 6pol. Para rodas de 56-82pol (1.5x-1.6x)."),
            new SuspStat("0.28", "0.10", "0.52", "38000", "ALTA_2",     "Suspensao ALTA 2",    "Lift: 7pol. Para rodas de 60-90pol (1.6x-1.8x). Bastante altura."),
            new SuspStat("0.33", "0.10", "0.56", "48000", "LIFTED_1",   "Suspensao LIFTED 1",  "Lift: 8pol. Para rodas de 66-102pol (1.8x-2.0x). Lifted truck."),
            new SuspStat("0.39", "0.11", "0.60", "58000", "LIFTED_2",   "Suspensao LIFTED 2",  "Lift: 10pol. Para rodas de 80-120pol (2.0x-2.25x). Monster truck."),
            new SuspStat("0.46", "0.12", "0.64", "68000", "MONSTER_1",  "Suspensao MONSTER 1", "Lift: 12pol. Para rodas de 100-130pol (2.25x-2.5x). Passa por cima de tudo."),
            new SuspStat("0.54", "0.13", "0.68", "80000", "MONSTER_2",  "Suspensao MONSTER 2", "Lift: 14pol. Para rodas de 110-153pol (2.5x-3.0x). Extremo."),
            new SuspStat("0.65", "0.13", "0.72", "92000", "EXTREMA",    "Suspensao EXTREMA",   "Lift: 16pol. Para rodas de 130-153pol (2.75x-3.0x). Altura absurda."),
            new SuspStat("0.80", "0.14", "0.78", "99999", "DEUS",       "Suspensao DEUS",      "Lift: 20pol. QUALQUER roda cabe. Indestrutivel. Sem limites."),
        };
        const string WinchLen = "100";
        const string WinchStr = "20.0";

        const RegexOptions RO = RegexOptions.CultureInvariant;
        static readonly Regex ReMaxDelta = new Regex("MaxDeltaAngVel=\"[^\"]+\"", RO);
        static readonly Regex ReTemplateWord = new Regex("_template=\"(\\w+)\"", RO);
        static readonly Regex ReWidth = new Regex("(Width(?:Rear)?)\\s*=\\s*\"([0-9.]+)\"", RO);
        static readonly Regex ReWheelsDamage = new Regex("(<TruckWheels[^>]*?)DamageCapacity=\"[^\"]+\"", RO);
        static readonly Regex ReTire = new Regex("<TruckTire\\s+([^>]*?)>\\s*(.*?)</TruckTire>", RO | RegexOptions.Singleline);
        static readonly Regex ReMesh = new Regex("Mesh=\"([^\"]+)\"", RO);
        static readonly Regex ReTemplate = new Regex("_template=\"([^\"]+)\"", RO);
        static readonly Regex ReName = new Regex("Name=\"([^\"]+)\"", RO);
        static readonly Regex ReWfTemplate = new Regex("<WheelFriction[^>]*_template=\"([^\"]+)\"", RO);
        static readonly Regex ReSafeName = new Regex("[^a-zA-Z0-9_]", RO);
        static readonly Regex ReDiffLock = new Regex("DiffLockType=\"(\\w+)\"", RO);
        static readonly Regex ReSnorkel = new Regex("<Snorkel[^/>]+/>", RO);
        static readonly Regex ReOrigin = new Regex("Origin=\"\\(([^;]+);\\s*([^;]+);\\s*([^)]+)\\)\"", RO);
        static readonly Regex ReCompatibleWheels = new Regex("<CompatibleWheels[^/]*/>", RO);
        static readonly Regex ReScale = new Regex("Scale=\"([^\"]+)\"", RO);
        static readonly Regex ReType = new Regex("Type=\"([^\"]+)\"", RO);
        static readonly Regex ReOffsetZ = new Regex("OffsetZ=\"([^\"]+)\"", RO);
        static readonly Regex ReRearOffsetZ = new Regex("RearOffsetZ=\"([^\"]+)\"", RO);
        public static readonly Regex ReEngineSocket = new Regex("<EngineSocket[^>]*Type=\"([^\"]+)\"", RO);
        public static readonly Regex ReGearboxSocket = new Regex("<GearboxSocket[^>]*Type=\"([^\"]+)\"", RO);
        public static readonly Regex ReWinchSocket = new Regex("<WinchUpgradeSocket[^>]*Type=\"([^\"]+)\"", RO);
        public static readonly Regex ReWheelRef = new Regex("<CompatibleWheels[^>]*Type=\"([^\"]+)\"", RO);

        static string ReplaceFirst(string s, string oldValue, string newValue)
        {
            int i = s.IndexOf(oldValue, StringComparison.Ordinal);
            if (i < 0) return s;
            return s.Substring(0, i) + newValue + s.Substring(i + oldValue.Length);
        }

        static bool Has(string s, string v) { return s.IndexOf(v, StringComparison.Ordinal) >= 0; }

        public static string ModEngine(string content, string filename)
        {
            content = ReMaxDelta.Replace(content, "MaxDeltaAngVel=\"0.001\"");
            if (!Has(content, "</EngineVariants>")) return content;
            Match tmpl = ReTemplateWord.Match(content);
            string template = tmpl.Success ? tmpl.Groups[1].Value : "Engine";
            List<string> entries = new List<string>();
            foreach (EngineStat st in Engines)
            {
                entries.Add(
                    "\t<Engine\r\n" +
                    "\t\t_template=\"" + template + "\"\r\n" +
                    "\t\tCriticalDamageThreshold=\"0.99\"\r\n" +
                    "\t\tDamageCapacity=\"" + st.Damage + "\"\r\n" +
                    "\t\tDamagedConsumptionModifier=\"1.0\"\r\n" +
                    "\t\tEngineResponsiveness=\"" + st.Resp + "\"\r\n" +
                    "\t\tFuelConsumption=\"" + st.Fuel + "\"\r\n" +
                    "\t\tName=\"op_engine_" + st.Id + "\"\r\n" +
                    "\t\tTorque=\"" + st.Torque + "\"\r\n" +
                    "\t\tDamagedMinTorqueMultiplier=\"1.0\"\r\n" +
                    "\t\tDamagedMaxTorqueMultiplier=\"1.0\"\r\n" +
                    "\t>\r\n" +
                    "\t\t<GameData\r\n" +
                    "\t\t\tPrice=\"100\"\r\n" +
                    "\t\t\tUnlockByExploration=\"false\"\r\n" +
                    "\t\t\tUnlockByRank=\"1\"\r\n" +
                    "\t\t>\r\n" +
                    "\t\t\t<UiDesc\r\n" +
                    "\t\t\t\tUiDesc=\"UI_ENGINE_" + st.Tag + "_DESC\"\r\n" +
                    "\t\t\t\tUiIcon30x30=\"\"\r\n" +
                    "\t\t\t\tUiIcon40x40=\"\"\r\n" +
                    "\t\t\t\tUiName=\"UI_ENGINE_" + st.Tag + "_NAME\"\r\n" +
                    "\t\t\t/>\r\n" +
                    "\t\t</GameData>\r\n" +
                    "\t</Engine>");
            }
            string insert = "\r\n" + string.Join("\r\n", entries) + "\r\n";
            return content.Replace("</EngineVariants>", insert + "</EngineVariants>");
        }

        public static string ModGearbox(string content, string filename)
        {
            if (!Has(content, "</GearboxVariants>")) return content;
            List<string> entries = new List<string>();
            foreach (GearboxStat st in Gearboxes)
            {
                int gc = st.Gears;
                double mv = st.MaxVel;
                double[] speeds = new double[gc];
                List<string> gears = new List<string>();
                for (int g = 0; g < gc; g++)
                    speeds[g] = Py.Round(1.41 * Math.Pow(mv / 1.41, (double)g / (gc - 1)), 2);
                for (int i = 0; i < gc; i++)
                {
                    double fm = Py.Round(1.8 - (1.0 / Math.Max(gc - 1, 1)) * i, 2);
                    if (0.7 > fm) fm = 0.7;
                    gears.Add("\t\t<Gear AngVel=\"" + Py.Repr(speeds[i]) + "\" FuelModifier=\"" + Py.Repr(fm) + "\" />");
                }
                double rv = 1.5;
                double hv = Py.Round(speeds[gc - 2] + (speeds[gc - 1] - speeds[gc - 2]) * 0.5, 1);
                string gearsStr = string.Join("\r\n", gears);
                entries.Add(
                    "\t<Gearbox\r\n" +
                    "\t\tAWDConsumptionModifier=\"0.0\"\r\n" +
                    "\t\tCriticalDamageThreshold=\"0.99\"\r\n" +
                    "\t\tDamageCapacity=\"" + st.Damage + "\"\r\n" +
                    "\t\tDamagedConsumptionModifier=\"1.0\"\r\n" +
                    "\t\tFuelConsumption=\"1.0\"\r\n" +
                    "\t\tIdleFuelModifier=\"0.1\"\r\n" +
                    "\t\tName=\"op_gearbox_" + st.Id + "\"\r\n" +
                    "\t\tMinBreakFreq=\"0.0\"\r\n" +
                    "\t\tMaxBreakFreq=\"0.0\"\r\n" +
                    "\t>\r\n" +
                    "\t\t<ReverseGear AngVel=\"" + Py.Repr(rv) + "\" FuelModifier=\"1.1\" />\r\n" +
                    "\t\t<HighGear AngVel=\"" + Py.Repr(hv) + "\" FuelModifier=\"1.0\" />\r\n" +
                    gearsStr + "\r\n" +
                    "\t\t<GameData\r\n" +
                    "\t\t\tPrice=\"100\"\r\n" +
                    "\t\t\tUnlockByExploration=\"false\"\r\n" +
                    "\t\t\tUnlockByRank=\"1\"\r\n" +
                    "\t\t>\r\n" +
                    "\t\t\t<GearboxParams\r\n" +
                    "\t\t\t\tIsHighGearExists=\"true\"\r\n" +
                    "\t\t\t\tIsLowerGearExists=\"true\"\r\n" +
                    "\t\t\t\tIsLowerPlusGearExists=\"false\"\r\n" +
                    "\t\t\t\tIsLowerMinusGearExists=\"false\"\r\n" +
                    "\t\t\t/>\r\n" +
                    "\t\t\t<UiDesc\r\n" +
                    "\t\t\t\tUiDesc=\"UI_GEARBOX_" + st.Tag + "_DESC\"\r\n" +
                    "\t\t\t\tUiIcon30x30=\"\"\r\n" +
                    "\t\t\t\tUiIcon40x40=\"\"\r\n" +
                    "\t\t\t\tUiName=\"UI_GEARBOX_" + st.Tag + "_NAME\"\r\n" +
                    "\t\t\t/>\r\n" +
                    "\t\t</GameData>\r\n" +
                    "\t</Gearbox>");
            }
            string insert = "\r\n" + string.Join("\r\n", entries) + "\r\n";
            return content.Replace("</GearboxVariants>", insert + "</GearboxVariants>");
        }

        public static string ModWinch(string content, string filename)
        {
            if (!Has(content, "</WinchVariants>")) return content;
            string entry =
                "\t<Winch\r\n" +
                "\t\tName=\"op_winch_deus\"\r\n" +
                "\t\tLength=\"" + WinchLen + "\"\r\n" +
                "\t\tStrengthMult=\"" + WinchStr + "\"\r\n" +
                "\t\tIsEngineIgnitionRequired=\"false\"\r\n" +
                "\t>\r\n" +
                "\t\t<GameData\r\n" +
                "\t\t\tPrice=\"100\"\r\n" +
                "\t\t\tUnlockByExploration=\"false\"\r\n" +
                "\t\t\tUnlockByRank=\"1\"\r\n" +
                "\t\t>\r\n" +
                "\t\t\t<WinchParams\r\n" +
                "\t\t\t/>\r\n" +
                "\t\t\t<UiDesc\r\n" +
                "\t\t\t\tUiDesc=\"UI_WINCH_DEUS_DESC\"\r\n" +
                "\t\t\t\tUiIcon30x30=\"\"\r\n" +
                "\t\t\t\tUiIcon40x40=\"\"\r\n" +
                "\t\t\t\tUiName=\"UI_WINCH_DEUS_NAME\"\r\n" +
                "\t\t\t/>\r\n" +
                "\t\t</GameData>\r\n" +
                "\t</Winch>";
            string insert = "\r\n" + entry + "\r\n";
            return content.Replace("</WinchVariants>", insert + "</WinchVariants>");
        }

        public static string ModSuspension(string content, string filename)
        {
            if (!Has(content, "</SuspensionSetVariants>")) return content;
            string bas = Py.Stem(filename);
            List<string> entries = new List<string>();
            for (int i = 0; i < Suspensions.Length; i++)
            {
                SuspStat st = Suspensions[i];
                string h = st.H;
                string opId = "op" + (i + 1).ToString(CultureInfo.InvariantCulture);
                entries.Add(
                    "\t<SuspensionSet\r\n" +
                    "\t\t_template=\"Active\"\r\n" +
                    "\t\tCriticalDamageThreshold=\"0.99\"\r\n" +
                    "\t\tDamageCapacity=\"" + st.Damage + "\"\r\n" +
                    "\t\tBrokenWheelDamageMultiplier=\"0.01\"\r\n" +
                    "\t\tDeviationDelta=\".002\"\r\n" +
                    "\t\tName=\"" + bas + "_" + opId + "\"\r\n" +
                    "\t>\r\n" +
                    "\t\t<Suspension Height=\"" + h + "\" Strength=\"" + st.S + "\" Damping=\"" + st.D + "\" WheelType=\"front\" BrokenSuspensionMax=\"0.0\" SuspensionMin=\"-" + h + "\" SuspensionMax=\"0.3\" DeviationMax=\"0.15\" />\r\n" +
                    "\t\t<Suspension Height=\"" + h + "\" Strength=\"" + st.S + "\" Damping=\"" + st.D + "\" WheelType=\"rear\" BrokenSuspensionMax=\"0.0\" SuspensionMin=\"-" + h + "\" SuspensionMax=\"0.3\" DeviationMax=\"0.15\" />\r\n" +
                    "\t\t<GameData\r\n" +
                    "\t\t\tPrice=\"100\"\r\n" +
                    "\t\t\tUnlockByExploration=\"false\"\r\n" +
                    "\t\t\tUnlockByRank=\"1\"\r\n" +
                    "\t\t>\r\n" +
                    "\t\t\t<UiDesc\r\n" +
                    "\t\t\t\tUiDesc=\"UI_SUSP_" + st.Tag + "_DESC\"\r\n" +
                    "\t\t\t\tUiIcon30x30=\"\"\r\n" +
                    "\t\t\t\tUiIcon40x40=\"\"\r\n" +
                    "\t\t\t\tUiName=\"UI_SUSP_" + st.Tag + "_NAME\"\r\n" +
                    "\t\t\t/>\r\n" +
                    "\t\t</GameData>\r\n" +
                    "\t</SuspensionSet>");
            }
            string insert = "\r\n" + string.Join("\r\n", entries) + "\r\n";
            return content.Replace("</SuspensionSetVariants>", insert + "</SuspensionSetVariants>");
        }

        public static string ModWheels(string content, string filename)
        {
            if (!Has(content, "</TruckTires>")) return content;

            string fileId = filename.Replace("wheels_", "").Replace("wheel_", "").Replace(".xml", "");
            string[] parts = fileId.Split('_');
            string fileTag;
            if (parts.Length >= 2)
            {
                StringBuilder initials = new StringBuilder();
                foreach (string p in parts) if (p.Length > 0) initials.Append(p[0]);
                string last = parts[parts.Length - 1];
                fileTag = last.Length > 1 ? initials.ToString() + last.Substring(1) : initials.ToString();
            }
            else fileTag = fileId.Length > 8 ? fileId.Substring(0, 8) : fileId;

            content = ReWidth.Replace(content, delegate(Match m)
            {
                double val = Py.Float(m.Groups[2].Value);
                double nv = Py.Round(val * 2.5, 3);
                return m.Groups[1].Value + "=\"" + Py.Repr(nv) + "\"";
            });
            content = ReWheelsDamage.Replace(content, "${1}DamageCapacity=\"999999\"");

            MatchCollection tires = ReTire.Matches(content);
            if (tires.Count == 0) return content;

            List<string> order = new List<string>();
            Dictionary<string, string[]> seen = new Dictionary<string, string[]>(StringComparer.Ordinal);
            foreach (Match t in tires)
            {
                string attrs = t.Groups[1].Value;
                string inner = t.Groups[2].Value;
                Match meshM = ReMesh.Match(attrs);
                Match tmplM = ReTemplate.Match(attrs);
                Match nameM = ReName.Match(attrs);
                Match wfM = ReWfTemplate.Match(inner);
                if (meshM.Success && nameM.Success)
                {
                    string mesh = meshM.Groups[1].Value;
                    if (!seen.ContainsKey(mesh))
                    {
                        seen[mesh] = new string[] {
                            tmplM.Success ? tmplM.Groups[1].Value : "Offroad",
                            nameM.Groups[1].Value,
                            wfM.Success ? wfM.Groups[1].Value : null };
                        order.Add(mesh);
                    }
                }
            }

            List<string> entries = new List<string>();
            foreach (string mesh in order)
            {
                string[] info = seen[mesh];
                string safeName = ReSafeName.Replace(info[1], "_");
                string opName = "op_" + fileTag + "_" + safeName + "_god";
                string wfAttr = !string.IsNullOrEmpty(info[2]) ? " _template=\"" + info[2] + "\"" : "";
                entries.Add(
                    "\t\t<TruckTire _template=\"" + info[0] + "\" Mesh=\"" + mesh + "\" Name=\"" + opName + "\">\r\n" +
                    "\t\t\t<WheelFriction" + wfAttr + " BodyFriction=\"15.0\" BodyFrictionAsphalt=\"15.0\" SubstanceFriction=\"15.0\" IsIgnoreIce=\"true\" />\r\n" +
                    "\t\t\t<GameData\r\n" +
                    "\t\t\t\tPrice=\"100\"\r\n" +
                    "\t\t\t\tUnlockByExploration=\"false\"\r\n" +
                    "\t\t\t\tUnlockByRank=\"1\"\r\n" +
                    "\t\t\t>\r\n" +
                    "\t\t\t\t<UiDesc UiDesc=\"UI_TIRE_DEUS_DESC\" UiName=\"UI_TIRE_DEUS_NAME\" />\r\n" +
                    "\t\t\t</GameData>\r\n" +
                    "\t\t</TruckTire>");
            }
            string insert = "\r\n" + string.Join("\r\n", entries) + "\r\n\t";
            return content.Replace("</TruckTires>", insert + "</TruckTires>");
        }

        public static string ModTruck(string content, string filename, out bool changed)
        {
            bool ch = false;

            Match m = ReDiffLock.Match(content);
            if (m.Success && m.Groups[1].Value != "Always")
            {
                content = content.Replace("DiffLockType=\"" + m.Groups[1].Value + "\"", "DiffLockType=\"Always\"");
                ch = true;
            }

            content = ReSnorkel.Replace(content, delegate(Match sm)
            {
                string full = sm.Value;
                Match om = ReOrigin.Match(full);
                if (om.Success)
                {
                    string x = om.Groups[1].Value.Trim();
                    string z = om.Groups[3].Value.Trim();
                    string newOrigin = "Origin=\"(" + x + "; 10.0; " + z + ")\"";
                    string oldOrigin = "Origin=\"(" + om.Groups[1].Value + "; " + om.Groups[2].Value.Trim() + "; " + om.Groups[3].Value + ")\"";
                    if (Has(full, oldOrigin))
                    {
                        ch = true;
                        return full.Replace(oldOrigin, newOrigin);
                    }
                }
                return full;
            });

            MatchCollection cwm = ReCompatibleWheels.Matches(content);
            if (cwm.Count > 0)
            {
                List<string> existing = new List<string>();
                foreach (Match c in cwm) existing.Add(c.Value);
                double[] mults = new double[] { 1.3, 1.45, 1.6 };
                HashSet<string> existingCombos = new HashSet<string>(StringComparer.Ordinal);
                foreach (string cw in existing)
                {
                    Match s1 = ReScale.Match(cw), t1 = ReType.Match(cw);
                    if (s1.Success && t1.Success) existingCombos.Add(s1.Groups[1].Value + "\u0000" + t1.Groups[1].Value);
                }
                List<string> newEntries = new List<string>();
                HashSet<string> seenCombos = new HashSet<string>(StringComparer.Ordinal);
                foreach (string cw in existing)
                {
                    Match scaleM = ReScale.Match(cw), typeM = ReType.Match(cw);
                    if (!scaleM.Success || !typeM.Success) continue;
                    double origScale = Py.Float(scaleM.Groups[1].Value);
                    string wtype = typeM.Groups[1].Value;
                    Match offM = ReOffsetZ.Match(cw), rearM = ReRearOffsetZ.Match(cw);
                    foreach (double mult in mults)
                    {
                        string ns = Py.Repr(Py.Round(origScale * mult, 3));
                        string combo = ns + "\u0000" + wtype;
                        if (existingCombos.Contains(combo) || seenCombos.Contains(combo)) continue;
                        seenCombos.Add(combo);
                        string attrs = "Scale=\"" + ns + "\" Type=\"" + wtype + "\"";
                        if (offM.Success) attrs = "OffsetZ=\"" + offM.Groups[1].Value + "\" " + attrs;
                        if (rearM.Success) attrs = "RearOffsetZ=\"" + rearM.Groups[1].Value + "\" " + attrs;
                        newEntries.Add("\t\t<CompatibleWheels " + attrs + " />");
                    }
                }
                if (newEntries.Count > 0)
                {
                    string lastCw = existing[existing.Count - 1];
                    content = ReplaceFirst(content, lastCw, lastCw + "\r\n" + string.Join("\r\n", newEntries));
                    ch = true;
                }
            }
            changed = ch;
            return content;
        }

        public static string OpStrings()
        {
            List<string> s = new List<string>();
            foreach (EngineStat st in Engines)
            {
                s.Add("UI_ENGINE_" + st.Tag + "_NAME\t\t\t\t\"" + st.Name + "\"");
                s.Add("UI_ENGINE_" + st.Tag + "_DESC\t\t\t\t\"" + st.Desc + "\"");
            }
            foreach (SuspStat st in Suspensions)
            {
                s.Add("UI_SUSP_" + st.Tag + "_NAME\t\t\t\t\"" + st.Name + "\"");
                s.Add("UI_SUSP_" + st.Tag + "_DESC\t\t\t\t\"" + st.Desc + "\"");
            }
            string[][] fixos = new string[][] {
                new string[] { "GEARBOX", "8A", "8 Marchas 45km/h", "~45 km/h. Forca bruta para lama, neve e carga pesada." },
                new string[] { "GEARBOX", "8B", "8 Marchas 49km/h", "~49 km/h. Equilibrado para trilha e estrada." },
                new string[] { "GEARBOX", "8C", "8 Marchas 52km/h", "~52 km/h. Rapido em estrada e terreno misto." },
                new string[] { "GEARBOX", "8D", "8 Marchas 56km/h", "~56 km/h. Velocidade maxima, feito pra estrada." },
                new string[] { "WINCH", "DEUS", "Guincho DEUS", "Alcance 100m. Forca 20x. Funciona sem motor ligado. Puxa qualquer coisa." },
                new string[] { "TIRE", "DEUS", "Pneu DEUS", "Grip 15.0 em tudo. OP sem perder contato com o solo." },
            };
            foreach (string[] f in fixos)
            {
                s.Add("UI_" + f[0] + "_" + f[1] + "_NAME\t\t\t\t\"" + f[2] + "\"");
                s.Add("UI_" + f[0] + "_" + f[1] + "_DESC\t\t\t\t\"" + f[3] + "\"");
            }
            return string.Join("\r\n", s) + "\r\n";
        }

        public static List<string> SplitStrip(string v)
        {
            List<string> r = new List<string>();
            foreach (string p in v.Split(',')) r.Add(p.Trim());
            return r;
        }

        // select_op_files do original (sorted() do Python e estavel)
        public static HashSet<string> SelectOpFiles(List<KeyValuePair<string, List<string>>> refs)
        {
            List<int> idx = new List<int>();
            for (int i = 0; i < refs.Count; i++) idx.Add(i);
            idx.Sort(delegate(int a, int b)
            {
                int c = refs[a].Value.Count.CompareTo(refs[b].Value.Count);
                return c != 0 ? c : a.CompareTo(b);
            });
            HashSet<string> op = new HashSet<string>(StringComparer.Ordinal);
            HashSet<string> covered = new HashSet<string>(StringComparer.Ordinal);
            foreach (int i in idx)
            {
                if (refs[i].Value.Count == 1) { op.Add(refs[i].Value[0]); covered.Add(refs[i].Key); }
            }
            foreach (KeyValuePair<string, List<string>> kv in refs)
            {
                if (covered.Contains(kv.Key)) continue;
                foreach (string f in kv.Value) if (op.Contains(f)) { covered.Add(kv.Key); break; }
            }
            foreach (int i in idx)
            {
                KeyValuePair<string, List<string>> kv = refs[i];
                if (covered.Contains(kv.Key)) continue;
                bool already = false;
                foreach (string f in kv.Value) if (op.Contains(f)) { already = true; break; }
                if (already) { covered.Add(kv.Key); continue; }
                op.Add(kv.Value[0]);
                covered.Add(kv.Key);
            }
            return op;
        }

        public static HashSet<string> SelectWheelFilesAll(List<KeyValuePair<string, List<string>>> refs, HashSet<string> existing)
        {
            HashSet<string> all = new HashSet<string>(StringComparer.Ordinal);
            foreach (KeyValuePair<string, List<string>> kv in refs)
                foreach (string f in kv.Value) if (existing.Contains(f)) all.Add(f);
            return all;
        }
    }

    // Edita a opcao de inicializacao de um jogo no localconfig.vdf da Steam.
    // Mexe so no valor LaunchOptions do jogo e preserva o resto do arquivo byte a byte.
    public static class SteamVdf
    {
        sealed class Tok { public char Kind; public int Start, End; public string Value; }
        sealed class Node
        {
            public string Key; public int Depth; public int ValueTok = -1; public int OpenTok = -1;
            public List<Node> Children = new List<Node>();
        }

        static List<Tok> Tokenize(string t)
        {
            List<Tok> r = new List<Tok>();
            int i = 0, n = t.Length;
            while (i < n)
            {
                char c = t[i];
                if (c == '"')
                {
                    int st = i; i++;
                    StringBuilder sb = new StringBuilder();
                    while (i < n && t[i] != '"')
                    {
                        if (t[i] == '\\' && i + 1 < n)
                        {
                            char e = t[i + 1];
                            if (e == 'n') sb.Append('\n'); else if (e == 't') sb.Append('\t'); else sb.Append(e);
                            i += 2; continue;
                        }
                        sb.Append(t[i]); i++;
                    }
                    if (i >= n) throw new InvalidDataException("vdf: aspas sem fechar");
                    i++;
                    Tok k = new Tok(); k.Kind = 's'; k.Start = st; k.End = i; k.Value = sb.ToString(); r.Add(k);
                }
                else if (c == '{' || c == '}') { Tok k = new Tok(); k.Kind = c; k.Start = i; k.End = i + 1; r.Add(k); i++; }
                else if (c == '/' && i + 1 < n && t[i + 1] == '/') { while (i < n && t[i] != '\n') i++; }
                else if (char.IsWhiteSpace(c)) i++;
                else if (c == '[') { while (i < n && t[i] != ']' && t[i] != '\n') i++; if (i < n) i++; }
                else
                {
                    int st = i;
                    while (i < n && !char.IsWhiteSpace(t[i]) && t[i] != '{' && t[i] != '}' && t[i] != '"') i++;
                    Tok k = new Tok(); k.Kind = 's'; k.Start = st; k.End = i; k.Value = t.Substring(st, i - st); r.Add(k);
                }
            }
            return r;
        }

        static List<Node> ParseList(List<Tok> toks, ref int p, int depth, bool top)
        {
            List<Node> list = new List<Node>();
            while (p < toks.Count)
            {
                Tok t = toks[p];
                if (t.Kind == '}') { if (top) throw new InvalidDataException("vdf: } sobrando"); return list; }
                if (t.Kind != 's') throw new InvalidDataException("vdf: esperava uma chave");
                Node nd = new Node(); nd.Key = t.Value; nd.Depth = depth; p++;
                if (p >= toks.Count) throw new InvalidDataException("vdf: fim inesperado");
                if (toks[p].Kind == 's') { nd.ValueTok = p; p++; }
                else if (toks[p].Kind == '{')
                {
                    nd.OpenTok = p; p++;
                    nd.Children = ParseList(toks, ref p, depth + 1, false);
                    if (p >= toks.Count || toks[p].Kind != '}') throw new InvalidDataException("vdf: bloco sem fechar");
                    p++;
                }
                else throw new InvalidDataException("vdf: valor invalido");
                list.Add(nd);
            }
            if (!top) throw new InvalidDataException("vdf: bloco sem fechar");
            return list;
        }

        static Node Child(Node n, string key)
        {
            if (n == null) return null;
            foreach (Node c in n.Children) if (c.OpenTok >= 0 && string.Equals(c.Key, key, StringComparison.OrdinalIgnoreCase)) return c;
            return null;
        }

        static Node Leaf(Node n, string key)
        {
            foreach (Node c in n.Children) if (c.ValueTok >= 0 && string.Equals(c.Key, key, StringComparison.OrdinalIgnoreCase)) return c;
            return null;
        }

        public static string Escape(string v) { return v.Replace("\\", "\\\\").Replace("\"", "\\\""); }

        static string ComputeNew(string old, string wrapper, bool add)
        {
            string quoted = "\"" + wrapper + "\"";
            bool has = old.IndexOf(wrapper, StringComparison.OrdinalIgnoreCase) >= 0;
            if (add)
            {
                if (has) return old;
                if (old.Trim().Length == 0) return quoted + " %command%";
                int idx = old.IndexOf("%command%", StringComparison.OrdinalIgnoreCase);
                if (idx >= 0) return old.Substring(0, idx) + quoted + " " + old.Substring(idx);
                return quoted + " %command% " + old.Trim();
            }
            if (!has) return old;
            string r = Regex.Replace(old, Regex.Escape(quoted) + "\\s*", "", RegexOptions.IgnoreCase);
            r = r.Trim();
            // "%command% -x" equivale a "-x" na Steam; volta ao formato que a pessoa tinha antes
            if (r.StartsWith("%command%", StringComparison.OrdinalIgnoreCase)) r = r.Substring(9).Trim();
            return r;
        }

        // Devolve o texto novo do localconfig.vdf (igual ao original se nada mudou).
        // add=true poe o wrapper antes do %command%; add=false tira o wrapper.
        public static string Apply(string text, string appId, string wrapper, bool add, out bool changed, out string oldValue, out string newValue)
        {
            changed = false; oldValue = ""; newValue = "";
            List<Tok> toks = Tokenize(text);
            int p = 0;
            List<Node> roots = ParseList(toks, ref p, 0, true);
            Node apps = null;
            foreach (Node r in roots)
            {
                apps = Child(Child(Child(Child(r, "Software"), "Valve"), "Steam"), "apps");
                if (apps != null) break;
            }
            if (apps == null) throw new InvalidDataException("vdf: bloco apps nao encontrado");
            string nl = text.Contains("\r\n") ? "\r\n" : "\n";
            Node app = Child(apps, appId);
            Node lo = app != null ? Leaf(app, "LaunchOptions") : null;
            oldValue = lo != null ? toks[lo.ValueTok].Value : "";
            newValue = ComputeNew(oldValue, wrapper, add);
            if (newValue == oldValue) return text;
            changed = true;
            string lit = "\"" + Escape(newValue) + "\"";
            if (lo != null)
            {
                Tok v = toks[lo.ValueTok];
                return text.Substring(0, v.Start) + lit + text.Substring(v.End);
            }
            if (app != null)
            {
                int at = toks[app.OpenTok].End;
                string tabs = new string('\t', app.Depth + 1);
                return text.Substring(0, at) + nl + tabs + "\"LaunchOptions\"\t\t" + lit + text.Substring(at);
            }
            int ap = toks[apps.OpenTok].End;
            string t1 = new string('\t', apps.Depth + 1), t2 = new string('\t', apps.Depth + 2);
            return text.Substring(0, ap) + nl + t1 + "\"" + appId + "\"" + nl + t1 + "{" + nl + t2 + "\"LaunchOptions\"\t\t" + lit + nl + t1 + "}" + text.Substring(ap);
        }

        // Valor atual da opcao de inicializacao do jogo (vazio se nao houver)
        public static string Get(string text, string appId)
        {
            bool ch; string o, n;
            Apply(text, appId, "\u0001", false, out ch, out o, out n);
            return o;
        }
    }

    public sealed class BuildResult
    {
        public int Entries;
        public int Modified;
        public Dictionary<string, int> Counts = new Dictionary<string, int>();
        public List<string> ModifiedPaths = new List<string>();
        public List<string> Warnings = new List<string>();
        public int SelectedEngines, SelectedGearboxes, SelectedWinches, SelectedWheels;
    }

    public static class Builder
    {
        public const string Marker = "UI_ENGINE_I6T_NAME";

        static void Count(BuildResult r, string k)
        {
            int v;
            r.Counts.TryGetValue(k, out v);
            r.Counts[k] = v + 1;
        }

        // Aplica a logica OP ao pak vanilla e grava o resultado em outPath
        public static BuildResult Build(string vanillaPath, string outPath)
        {
            ZArchive z = ZArchive.Load(vanillaPath);
            UTF8Encoding utf8Strict = new UTF8Encoding(false, true);
            UTF8Encoding utf8Out = new UTF8Encoding(false);
            UnicodeEncoding u16Strict = new UnicodeEncoding(false, false, true);
            UnicodeEncoding u16Out = new UnicodeEncoding(false, false);
            BuildResult res = new BuildResult();
            res.Entries = z.Entries.Count;

            // PASS 0: sockets dos caminhoes e arquivos de roda existentes
            List<KeyValuePair<string, List<string>>> engRefs = new List<KeyValuePair<string, List<string>>>();
            List<KeyValuePair<string, List<string>>> gbRefs = new List<KeyValuePair<string, List<string>>>();
            List<KeyValuePair<string, List<string>>> wiRefs = new List<KeyValuePair<string, List<string>>>();
            List<KeyValuePair<string, List<string>>> whRefs = new List<KeyValuePair<string, List<string>>>();
            foreach (ZEntry e in z.Entries)
            {
                string path = e.Path;
                if (!path.Contains("/classes/trucks/") || !path.EndsWith(".xml", StringComparison.Ordinal)) continue;
                string text;
                try { text = utf8Strict.GetString(z.Read(e)); }
                catch (DecoderFallbackException) { res.Warnings.Add("UTF-8 invalido (scan): " + path); continue; }
                string truck = Py.Stem(Py.Basename(path));
                Match em = OpLogic.ReEngineSocket.Match(text);
                if (em.Success) engRefs.Add(new KeyValuePair<string, List<string>>(truck, OpLogic.SplitStrip(em.Groups[1].Value)));
                Match gm = OpLogic.ReGearboxSocket.Match(text);
                if (gm.Success) gbRefs.Add(new KeyValuePair<string, List<string>>(truck, OpLogic.SplitStrip(gm.Groups[1].Value)));
                Match wm = OpLogic.ReWinchSocket.Match(text);
                if (wm.Success) wiRefs.Add(new KeyValuePair<string, List<string>>(truck, OpLogic.SplitStrip(wm.Groups[1].Value)));
                MatchCollection wf = OpLogic.ReWheelRef.Matches(text);
                if (wf.Count > 0)
                {
                    List<string> l = new List<string>();
                    foreach (Match x in wf) l.Add(x.Groups[1].Value.Trim());
                    whRefs.Add(new KeyValuePair<string, List<string>>(truck, l));
                }
            }
            HashSet<string> existingWheels = new HashSet<string>(StringComparer.Ordinal);
            foreach (ZEntry e in z.Entries)
                if (e.Path.Contains("/classes/wheels/") && e.Path.EndsWith(".xml", StringComparison.Ordinal))
                    existingWheels.Add(Py.Stem(Py.Basename(e.Path)));

            HashSet<string> engSel = OpLogic.SelectOpFiles(engRefs);
            HashSet<string> gbSel = OpLogic.SelectOpFiles(gbRefs);
            HashSet<string> wiSel = OpLogic.SelectOpFiles(wiRefs);
            HashSet<string> whSel = OpLogic.SelectWheelFilesAll(whRefs, existingWheels);
            res.SelectedEngines = engSel.Count; res.SelectedGearboxes = gbSel.Count;
            res.SelectedWinches = wiSel.Count; res.SelectedWheels = whSel.Count;

            // PASS 1: gerar os arquivos modificados
            string opText = OpLogic.OpStrings();
            Dictionary<int, byte[]> repl = new Dictionary<int, byte[]>();
            for (int i = 0; i < z.Entries.Count; i++)
            {
                ZEntry e = z.Entries[i];
                string path = e.Path;
                string fname = Py.Basename(path);
                string stem = Py.Stem(fname);
                bool isXml = path.EndsWith(".xml", StringComparison.Ordinal);
                string cat = null;
                if (path.Contains("/classes/engines/") && isXml) { if (engSel.Contains(stem)) cat = "engines"; }
                else if (path.Contains("/classes/gearboxes/") && isXml) { if (gbSel.Contains(stem)) cat = "gearboxes"; }
                else if (path.Contains("/classes/winches/") && isXml) { if (wiSel.Contains(stem)) cat = "winches"; }
                else if (path.Contains("/classes/suspensions/") && isXml) cat = "suspensions";
                else if (path.Contains("/classes/wheels/") && isXml) { if (whSel.Contains(stem)) cat = "wheels"; }
                else if (path.Contains("/classes/trucks/") && isXml) cat = "trucks";
                else if (path.StartsWith("[strings]/", StringComparison.Ordinal) && path.EndsWith(".str", StringComparison.Ordinal)) cat = "strings";
                if (cat == null) continue;

                byte[] raw = z.Read(e);
                if (cat == "strings")
                {
                    string st;
                    try
                    {
                        if (raw.Length >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) st = u16Strict.GetString(raw, 2, raw.Length - 2);
                        else st = u16Strict.GetString(raw);
                    }
                    catch (DecoderFallbackException) { res.Warnings.Add("UTF-16 invalido: " + path); continue; }
                    if (!st.EndsWith("\r\n", StringComparison.Ordinal)) st = st.TrimEnd('\r', '\n') + "\r\n";
                    st = st + opText;
                    byte[] body = u16Out.GetBytes(st);
                    byte[] outb = new byte[body.Length + 2];
                    outb[0] = 0xFF; outb[1] = 0xFE;
                    Buffer.BlockCopy(body, 0, outb, 2, body.Length);
                    repl[i] = outb;
                    Count(res, cat);
                    res.ModifiedPaths.Add(path);
                    continue;
                }

                string text;
                try { text = utf8Strict.GetString(raw); }
                catch (DecoderFallbackException) { res.Warnings.Add("UTF-8 invalido: " + path); continue; }

                string nt; bool changed;
                try
                {
                    if (cat == "engines") { nt = OpLogic.ModEngine(text, fname); changed = nt != text; }
                    else if (cat == "gearboxes") { nt = OpLogic.ModGearbox(text, fname); changed = nt != text; }
                    else if (cat == "winches") { nt = OpLogic.ModWinch(text, fname); changed = nt != text; }
                    else if (cat == "suspensions") { nt = OpLogic.ModSuspension(text, fname); changed = nt != text; }
                    else if (cat == "wheels") { nt = OpLogic.ModWheels(text, fname); changed = nt != text; }
                    else nt = OpLogic.ModTruck(text, fname, out changed);
                }
                catch (FormatException ex) { res.Warnings.Add("valor invalido em " + path + ": " + ex.Message); continue; }

                if (changed && !string.IsNullOrEmpty(nt))
                {
                    repl[i] = utf8Out.GetBytes(nt);
                    Count(res, cat);
                    res.ModifiedPaths.Add(path);
                }
            }

            z.Write(outPath, repl);
            res.Modified = repl.Count;
            return res;
        }

        // true se o pak ja tem o OP aplicado (qualquer versao do mod)
        public static bool HasOpMarker(string pakPath)
        {
            ZArchive z = ZArchive.Load(pakPath);
            byte[] mk = Encoding.Unicode.GetBytes(Marker);
            byte[] mk2 = Encoding.ASCII.GetBytes("Name=\"op_engine_");
            foreach (ZEntry e in z.Entries)
            {
                bool isStr = e.Path.StartsWith("[strings]/", StringComparison.Ordinal) && e.Path.EndsWith(".str", StringComparison.Ordinal);
                bool isEng = e.Path.Contains("/classes/engines/") && e.Path.EndsWith(".xml", StringComparison.Ordinal);
                if (!isStr && !isEng) continue;
                byte[] b = z.Read(e);
                if (IndexOf(b, isStr ? mk : mk2) >= 0) return true;
            }
            return false;
        }

        static int IndexOf(byte[] hay, byte[] needle)
        {
            for (int i = 0; i + needle.Length <= hay.Length; i++)
            {
                int k = 0;
                while (k < needle.Length && hay[i + k] == needle[k]) k++;
                if (k == needle.Length) return i;
            }
            return -1;
        }

        // Confere o pak gerado contra o vanilla; devolve null se estiver tudo certo
        public static string Verify(string outPath, string vanillaPath)
        {
            ZArchive a = ZArchive.Load(vanillaPath);
            ZArchive b = ZArchive.Load(outPath);
            if (a.Entries.Count != b.Entries.Count) return "quantidade de arquivos diferente (" + a.Entries.Count + " x " + b.Entries.Count + ")";
            int diff = 0;
            for (int i = 0; i < a.Entries.Count; i++)
            {
                ZEntry x = a.Entries[i], y = b.Entries[i];
                if (!SameBytes(x.Name, y.Name)) return "nome diferente na posicao " + i + ": " + x.Path;
                if (x.Method != y.Method || x.Flag != y.Flag || x.EAttr != y.EAttr || x.MTime != y.MTime || x.MDate != y.MDate)
                    return "metadados diferentes em " + x.Path;
                byte[] cy;
                try { cy = b.Read(y); } catch (Exception ex) { return "arquivo corrompido " + y.Path + ": " + ex.Message; }
                if (x.Crc != y.Crc || x.USize != y.USize) diff++;
            }
            if (diff == 0) return "nenhum arquivo foi modificado";
            if (!HasOpMarker(outPath)) return "marcador do mod nao encontrado no pak gerado";
            return null;
        }

        // Le todas as entradas e confere o CRC de cada uma; devolve null se o pak estiver integro
        public static string ValidateZip(string path)
        {
            ZArchive z;
            try { z = ZArchive.Load(path); } catch (Exception ex) { return ex.Message; }
            if (z.Entries.Count == 0) return "pak vazio";
            foreach (ZEntry e in z.Entries)
            {
                try { z.Read(e); } catch (Exception ex) { return ex.Message; }
            }
            return null;
        }

        static bool SameBytes(byte[] a, byte[] b)
        {
            if (a.Length != b.Length) return false;
            for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
            return true;
        }
    }
}
'@

# ============================================================================
# Utilitarios
# ============================================================================
function Initialize-Dados {
    if (-not (Test-Path -LiteralPath $Dados)) { New-Item -ItemType Directory -Force -Path $Dados | Out-Null }
    if (-not (Test-Path -LiteralPath $PASTA_BACKUP)) { New-Item -ItemType Directory -Force -Path $PASTA_BACKUP | Out-Null }
}

function Write-Log([string]$texto) {
    try {
        Initialize-Dados
        if ((Test-Path -LiteralPath $ARQ_LOG) -and ((Get-Item -LiteralPath $ARQ_LOG).Length -gt 1MB)) {
            Move-Item -LiteralPath $ARQ_LOG -Destination ($ARQ_LOG + '.old') -Force
        }
        Add-Content -LiteralPath $ARQ_LOG -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  [' + $Modo + '] ' + $texto) -Encoding UTF8
    } catch { }
}

function Write-Msg([string]$texto, [string]$cor = 'Gray') {
    Write-Log $texto
    if (-not $Silencioso) { Write-Host $texto -ForegroundColor $cor }
}

function Read-Sim([string]$pergunta) {
    if ($Sim) { return $true }
    if ($Silencioso) { return $false }
    $r = Read-Host ($pergunta + ' (S/N)')
    return ($r -match '^\s*[sSyY]')
}

function Import-Nucleo {
    if (-not ('SnowRunnerOpMod.Builder' -as [type])) {
        $refs = @([System.Collections.Generic.HashSet[string]].Assembly.Location)
        Add-Type -TypeDefinition $CODIGO_CS -Language CSharp -ReferencedAssemblies $refs
    }
}

function Get-Sha256([string]$arquivo) {
    return (Get-FileHash -LiteralPath $arquivo -Algorithm SHA256).Hash
}

# os arquivos da Steam (vdf, acf) sao UTF-8 sem BOM; o Get-Content do PowerShell 5.1 leria como ANSI
function Read-Utf8([string]$arquivo) {
    return [System.IO.File]::ReadAllText($arquivo, [System.Text.Encoding]::UTF8)
}

function Get-Estado {
    if (Test-Path -LiteralPath $ARQ_ESTADO) {
        try { return (Get-Content -LiteralPath $ARQ_ESTADO -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}

# le um campo do estado sem quebrar se ele nao existir (estado antigo ou parcial)
function Get-Campo($obj, [string]$nome) {
    if ($null -eq $obj) { return $null }
    $p = $obj.PSObject.Properties[$nome]
    if ($p) { return $p.Value }
    return $null
}

function Test-VersaoMaisNova([string]$a, [string]$b) {
    try { return ([version]$a -gt [version]$b) } catch { return $false }
}

# grava o estado num arquivo temporario e troca de uma vez (um estado cortado ao meio perderia o Desativado)
function Save-Estado($estado) {
    Initialize-Dados
    $tmp = $ARQ_ESTADO + '.tmp'
    $estado | ConvertTo-Json | Set-Content -LiteralPath $tmp -Encoding UTF8
    if (Test-Path -LiteralPath $ARQ_ESTADO) { [System.IO.File]::Replace($tmp, $ARQ_ESTADO, [NullString]::Value) }
    else { Move-Item -LiteralPath $tmp -Destination $ARQ_ESTADO }
}

# liga o Desativado mantendo o resto do estado (backup e hashes continuam valendo)
function Save-Desativado($jogo) {
    $novo = [ordered]@{}
    $e = Get-Estado
    if ($e) { foreach ($p in $e.PSObject.Properties) { $novo[$p.Name] = $p.Value } }
    $novo['Desativado'] = $true
    if ($jogo) {
        $novo['Cliente'] = $jogo.Cliente
        if (-not $novo.Contains('BuildId')) { $novo['BuildId'] = $jogo.BuildId }
    }
    $novo['AtualizadoEm'] = (Get-Date).ToString('s')
    Save-Estado $novo
}

function Test-JogoAberto {
    return [bool](Get-Process -Name 'SnowRunner' -ErrorAction SilentlyContinue)
}

function Write-UltimoErro([string]$texto) {
    try {
        Initialize-Dados
        Set-Content -LiteralPath (Join-Path $Dados 'ultimo_erro.txt') -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $texto) -Encoding UTF8
    } catch { }
}

function Clear-UltimoErro {
    $f = Join-Path $Dados 'ultimo_erro.txt'
    if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
}

# ============================================================================
# Localizar o jogo (bibliotecas da Steam, appmanifest e buildid)
# ============================================================================
function Get-BibliotecasSteam {
    $raizes = New-Object System.Collections.Generic.List[string]
    foreach ($chave in @(
            @{ Caminho = 'HKCU:\Software\Valve\Steam'; Valor = 'SteamPath' },
            @{ Caminho = 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'; Valor = 'InstallPath' },
            @{ Caminho = 'HKLM:\SOFTWARE\Valve\Steam'; Valor = 'InstallPath' })) {
        try {
            $v = (Get-ItemProperty -LiteralPath $chave.Caminho -ErrorAction Stop).($chave.Valor)
            if ($v) { $raizes.Add(($v -replace '/', '\')) }
        } catch { }
    }
    $libs = New-Object System.Collections.Generic.List[string]
    foreach ($raiz in $raizes) {
        if (-not $libs.Contains($raiz)) { $libs.Add($raiz) }
        $vdf = Join-Path $raiz 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($m in [regex]::Matches((Read-Utf8 $vdf), '"path"\s+"([^"]+)"')) {
                $p = $m.Groups[1].Value -replace '\\\\', '\'
                if (-not $libs.Contains($p)) { $libs.Add($p) }
            }
        }
    }
    # discos fixos prontos (evita travar em unidade de rede ou removivel desconectada)
    $discos = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady })
    foreach ($d in $discos) {
        foreach ($sub in @('Program Files (x86)\Steam', 'Program Files\Steam', 'SteamLibrary', 'Steam', 'Games\Steam', 'Games\SteamLibrary', 'Jogos\Steam', 'Jogos\SteamLibrary')) {
            $p = Join-Path $d.RootDirectory.FullName $sub
            if (-not $libs.Contains($p)) { $libs.Add($p) }
        }
    }
    return $libs
}

function Get-ValorAcf([string]$texto, [string]$chave) {
    $m = [regex]::Match($texto, '"' + $chave + '"\s+"([^"]*)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

# buildid do appmanifest que fica 5 niveis acima de preload\paks\client
function Get-BuildDoCliente([string]$cli) {
    try {
        $acf = Join-Path $cli ('..\..\..\..\..\appmanifest_' + $APPID + '.acf')
        if (Test-Path -LiteralPath $acf) {
            $b = Get-ValorAcf (Read-Utf8 $acf) 'buildid'
            if ($b) { return $b }
        }
    } catch { }
    return 'desconhecido'
}

function Find-Jogo {
    if ($Cliente) {
        $c = $Cliente.TrimEnd('\')
        $bid = $BuildId
        if (-not $bid) { $bid = Get-BuildDoCliente $c }
        return [pscustomobject]@{ Cliente = $c; BuildId = $bid }
    }
    $libs = Get-BibliotecasSteam
    # 1a passada: bibliotecas que tem o appmanifest do jogo (a instalacao de verdade)
    foreach ($lib in $libs) {
        $acf = Join-Path $lib ('steamapps\appmanifest_' + $APPID + '.acf')
        if (-not (Test-Path -LiteralPath $acf)) { continue }
        $txt = Read-Utf8 $acf
        $inst = Get-ValorAcf $txt 'installdir'
        if (-not $inst) { $inst = 'SnowRunner' }
        $cli = Join-Path $lib ('steamapps\common\' + $inst + '\preload\paks\client')
        if (Test-Path -LiteralPath (Join-Path $cli 'initial.pak')) {
            $bid = $BuildId
            if (-not $bid) { $bid = Get-ValorAcf $txt 'buildid' }
            if (-not $bid) { $bid = 'desconhecido' }
            return [pscustomobject]@{ Cliente = $cli; BuildId = $bid }
        }
    }
    # 2a passada: pasta do jogo sem appmanifest
    foreach ($lib in $libs) {
        $cli = Join-Path $lib 'steamapps\common\SnowRunner\preload\paks\client'
        if (Test-Path -LiteralPath (Join-Path $cli 'initial.pak')) {
            return [pscustomobject]@{ Cliente = $cli; BuildId = (Get-BuildDoCliente $cli) }
        }
    }
    $cliEstado = Get-Campo (Get-Estado) 'Cliente'
    if ($cliEstado -and (Test-Path -LiteralPath (Join-Path $cliEstado 'initial.pak'))) {
        return [pscustomobject]@{ Cliente = $cliEstado; BuildId = (Get-BuildDoCliente $cliEstado) }
    }
    return $null
}

# aceita a pasta do jogo, a pasta client ou o proprio initial.pak
function Resolve-PastaCliente([string]$p) {
    if (-not $p) { return $null }
    $p = $p.Trim().Trim('"').Trim().TrimEnd('\')
    if ($p -match '\\initial\.pak$') { $p = [System.IO.Path]::GetDirectoryName($p) }
    if (Test-Path -LiteralPath (Join-Path $p 'initial.pak')) { return $p }
    foreach ($sub in @('preload\paks\client', 'SnowRunner\preload\paks\client', 'steamapps\common\SnowRunner\preload\paks\client')) {
        $c = Join-Path $p $sub
        if (Test-Path -LiteralPath (Join-Path $c 'initial.pak')) { return $c }
    }
    return $null
}

# ============================================================================
# Steam: opcao de inicializacao do SnowRunner (atualizacao automatica)
# ============================================================================
function Get-SteamRaiz {
    if ($Steam) { return $Steam }
    foreach ($chave in @(
            @{ Caminho = 'HKCU:\Software\Valve\Steam'; Valor = 'SteamPath' },
            @{ Caminho = 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam'; Valor = 'InstallPath' },
            @{ Caminho = 'HKLM:\SOFTWARE\Valve\Steam'; Valor = 'InstallPath' })) {
        try {
            $v = (Get-ItemProperty -LiteralPath $chave.Caminho -ErrorAction Stop).($chave.Valor)
            if ($v) {
                $v = $v -replace '/', '\'
                if (Test-Path -LiteralPath (Join-Path $v 'steam.exe')) { return $v }
            }
        } catch { }
    }
    return $null
}

function Get-LocalConfigs([string]$raiz) {
    $ud = Join-Path $raiz 'userdata'
    if (-not (Test-Path -LiteralPath $ud)) { return @() }
    return @(Get-ChildItem -LiteralPath $ud -Directory | ForEach-Object { Join-Path $_.FullName 'config\localconfig.vdf' } | Where-Object { Test-Path -LiteralPath $_ })
}

# com -Steam (pasta de teste) nunca mexe no processo da Steam de verdade
function Test-SteamAberta {
    if ($Steam) { return $false }
    return [bool](Get-Process -Name 'steam' -ErrorAction SilentlyContinue)
}

function Stop-Steam([string]$raiz) {
    Start-Process -FilePath (Join-Path $raiz 'steam.exe') -ArgumentList '-shutdown'
    $limite = (Get-Date).AddSeconds(90)
    while ((Test-SteamAberta) -and (Get-Date) -lt $limite) { Start-Sleep -Milliseconds 500 }
    if (Test-SteamAberta) { throw 'a Steam nao fechou a tempo' }
    Start-Sleep -Seconds 2
}

# Poe (ou tira) o iniciar.cmd na opcao de inicializacao do SnowRunner em todas as contas da Steam do PC.
# Devolve 'ok' (ja estava assim), 'feito', 'precisa-fechar' (Steam aberta e sem permissao para fechar) ou 'sem-steam'.
function Set-OpcaoSteam([string]$wrapper, [bool]$adicionar, [bool]$podeFechar) {
    $raiz = Get-SteamRaiz
    if (-not $raiz) { return 'sem-steam' }
    $arquivos = @(Get-LocalConfigs $raiz)
    if ($arquivos.Count -eq 0) { return 'sem-steam' }
    Import-Nucleo
    $enc = New-Object System.Text.UTF8Encoding($false)
    $pendentes = @()
    foreach ($a in $arquivos) {
        $ch = $false; $o = ''; $n = ''
        try {
            [void][SnowRunnerOpMod.SteamVdf]::Apply([IO.File]::ReadAllText($a, $enc), $APPID, $wrapper, $adicionar, [ref]$ch, [ref]$o, [ref]$n)
        } catch { Write-Log ('localconfig.vdf ilegivel, ignorado: ' + $a + ': ' + $_.Exception.Message); continue }
        if ($ch) { $pendentes += $a }
    }
    if ($pendentes.Count -eq 0) { return 'ok' }
    $fechou = $false
    if (Test-SteamAberta) {
        if (-not $podeFechar -and -not (Read-Sim 'A Steam precisa fechar por alguns segundos (ela abre de novo sozinha). Pode fechar agora?')) { return 'precisa-fechar' }
        Write-Msg 'Fechando a Steam por alguns segundos...'
        Stop-Steam $raiz
        $fechou = $true
    }
    try {
        foreach ($a in $pendentes) {
            # rele o arquivo: a Steam grava o localconfig.vdf ao fechar
            $ch = $false; $o = ''; $n = ''
            $novo = [SnowRunnerOpMod.SteamVdf]::Apply([IO.File]::ReadAllText($a, $enc), $APPID, $wrapper, $adicionar, [ref]$ch, [ref]$o, [ref]$n)
            if (-not $ch) { continue }
            Copy-Item -LiteralPath $a -Destination ($a + '.opmod-bak') -Force
            $tmp = $a + '.opmod-novo'
            [IO.File]::WriteAllText($tmp, $novo, $enc)
            if ([SnowRunnerOpMod.SteamVdf]::Get([IO.File]::ReadAllText($tmp, $enc), $APPID) -ne $n) {
                Remove-Item -LiteralPath $tmp -Force
                throw ('a conferencia do localconfig.vdf falhou: ' + $a)
            }
            [IO.File]::Replace($tmp, $a, [NullString]::Value)
            Write-Log ('LaunchOptions de ' + $a + ': [' + $o + '] -> [' + $n + ']')
        }
    } finally {
        if ($fechou) { Write-Msg 'Abrindo a Steam de novo...'; Start-Process -FilePath (Join-Path $raiz 'steam.exe') }
    }
    return 'feito'
}

# ============================================================================
# Backups do pak original
# ============================================================================
function Get-BackupsVanilla([string]$filtro) {
    if (-not (Test-Path -LiteralPath $PASTA_BACKUP)) { return @() }
    return @(Get-ChildItem -LiteralPath $PASTA_BACKUP -Filter $filtro | Sort-Object LastWriteTime -Descending)
}

# Guarda o pak original (conferido entrada por entrada) em backup\initial_vanilla_<build>_<sha12>.pak
function Save-BackupVanilla([string]$origem, [string]$bid, [string]$sha) {
    Initialize-Dados
    $erro = [SnowRunnerOpMod.Builder]::ValidateZip($origem)
    if ($erro) { throw ('o initial.pak do jogo esta corrompido (' + $erro + '); na Steam use Verificar integridade dos arquivos') }
    $destino = Join-Path $PASTA_BACKUP ('initial_vanilla_' + $bid + '_' + $sha.Substring(0, 12) + '.pak')
    if ((Test-Path -LiteralPath $destino) -and (Get-Sha256 $destino) -eq $sha) {
        Write-Msg '    o backup do original ja estava guardado'
    } else {
        $tmp = $destino + '.tmp'
        if (Test-Path -LiteralPath $destino) { $velho = Get-Item -LiteralPath $destino; if ($velho.IsReadOnly) { $velho.IsReadOnly = $false } }
        Copy-Item -LiteralPath $origem -Destination $tmp -Force
        $itmp = Get-Item -LiteralPath $tmp
        if ($itmp.IsReadOnly) { $itmp.IsReadOnly = $false }
        if ((Get-Sha256 $tmp) -ne $sha) { Remove-Item -LiteralPath $tmp -Force; throw 'a copia de backup do pak original nao confere' }
        Move-Item -LiteralPath $tmp -Destination $destino -Force
        Write-Msg ('    backup do original guardado em ' + $destino)
    }
    # a copia herda o "somente leitura" do pak do jogo; sem tirar, nao da para marcar a data nem apagar depois
    $item = Get-Item -LiteralPath $destino
    if ($item.IsReadOnly) { $item.IsReadOnly = $false }
    $item.LastWriteTime = Get-Date
    # mantem 3 backups: nunca apaga o atual nem o que o estado aponta
    # (caminhos normalizados: um estado antigo pode ter guardado o mesmo arquivo com "\.\" no meio)
    $protegidos = @(@($destino, (Get-Campo (Get-Estado) 'Backup')) | Where-Object { $_ } | ForEach-Object { [System.IO.Path]::GetFullPath($_) })
    $todos = @(Get-BackupsVanilla 'initial_vanilla_*.pak')
    $outros = @($todos | Where-Object { $protegidos -notcontains [System.IO.Path]::GetFullPath($_.FullName) })
    $vagas = 3 - @($todos | Where-Object { $protegidos -contains [System.IO.Path]::GetFullPath($_.FullName) }).Count
    if ($vagas -lt 0) { $vagas = 0 }
    if ($outros.Count -gt $vagas) { $outros | Select-Object -Skip $vagas | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force } }
    return $destino
}

# Acha um backup valido do pak original: o do estado (pelo hash), depois pelo hash em qualquer build, depois pelo build atual
function Find-VanillaValido([string]$bid) {
    $estado = Get-Estado
    $cands = New-Object System.Collections.Generic.List[string]
    $bkEstado = Get-Campo $estado 'Backup'
    if ($bkEstado) { $cands.Add($bkEstado) }
    $shaEstado = Get-Campo $estado 'VanillaSha256'
    if ($shaEstado -and $shaEstado.Length -ge 12) {
        foreach ($b in Get-BackupsVanilla ('initial_vanilla_*_' + $shaEstado.Substring(0, 12) + '.pak')) { $cands.Add($b.FullName) }
    }
    if ($bid -and $bid -ne 'desconhecido') {
        foreach ($b in Get-BackupsVanilla ('initial_vanilla_' + $bid + '_*.pak')) { $cands.Add($b.FullName) }
    }
    $vistos = @{}
    foreach ($cand in $cands) {
        $c = [System.IO.Path]::GetFullPath($cand)
        if ($vistos.ContainsKey($c) -or -not (Test-Path -LiteralPath $c)) { continue }
        $vistos[$c] = $true
        $sha = Get-Sha256 $c
        $esperado = ([System.IO.Path]::GetFileNameWithoutExtension($c) -split '_')[-1]
        if ($sha.Substring(0, 12) -ne $esperado) { Write-Log ('backup com hash errado, ignorado: ' + $c); continue }
        if ([SnowRunnerOpMod.Builder]::ValidateZip($c)) { Write-Log ('backup corrompido, ignorado: ' + $c); continue }
        if ([SnowRunnerOpMod.Builder]::HasOpMarker($c)) { Write-Log ('backup com OP, ignorado: ' + $c); continue }
        return [pscustomobject]@{ Caminho = $c; Sha = $sha }
    }
    return $null
}

# ============================================================================
# Gerar e instalar
# ============================================================================
function Invoke-Gerar([string]$origem, [string]$destino) {
    Import-Nucleo
    $tmp = $destino + '.opmod-novo'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    $inicio = Get-Date
    try {
        $r = [SnowRunnerOpMod.Builder]::Build($origem, $tmp)
        $erro = [SnowRunnerOpMod.Builder]::Verify($tmp, $origem)
        if (-not $erro) {
            # se o jogo mudou o formato dos arquivos e o OP nao achou onde entrar, nao instala um pak "OP" pela metade
            $faltando = @()
            foreach ($k in @('engines', 'gearboxes', 'suspensions', 'wheels', 'trucks', 'strings')) {
                if (-not $r.Counts.ContainsKey($k) -or $r.Counts[$k] -eq 0) { $faltando += $k }
            }
            if ($faltando.Count -gt 0) { $erro = 'o formato dos arquivos do jogo mudou e o OP nao achou onde entrar em: ' + ($faltando -join ', ') }
        }
        if ($erro) { throw ('o pak gerado nao passou na verificacao: ' + $erro) }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
    foreach ($w in $r.Warnings) { Write-Log ('aviso: ' + $w) }
    $partes = @()
    foreach ($k in @('engines', 'gearboxes', 'winches', 'suspensions', 'wheels', 'trucks', 'strings')) {
        if ($r.Counts.ContainsKey($k)) { $partes += ($k + '=' + $r.Counts[$k]) }
    }
    Write-Msg ('    ' + $r.Modified + ' arquivos modificados de ' + $r.Entries + ' (' + ($partes -join ', ') + ') em ' + [int]((Get-Date) - $inicio).TotalSeconds + 's')
    return [pscustomobject]@{ Temporario = $tmp; Resultado = $r }
}

function Get-ErroBase($ex) {
    while ($ex.InnerException) { $ex = $ex.InnerException }
    return $ex
}

# Troca o initial.pak de forma atomica; nunca deixa o jogo sem initial.pak nem o temporario para tras
function Install-Pak([string]$tmp, [string]$alvo) {
    $anterior = $alvo + '.opmod-anterior'
    try {
        if (Test-JogoAberto) { throw 'o SnowRunner esta aberto; feche o jogo e rode de novo' }
        if (Test-Path -LiteralPath $alvo) {
            $item = Get-Item -LiteralPath $alvo
            if ($item.IsReadOnly) { $item.IsReadOnly = $false }
        }
        if (Test-Path -LiteralPath $anterior) { Remove-Item -LiteralPath $anterior -Force }
        for ($t = 1; $t -le 5; $t++) {
            try {
                if (Test-Path -LiteralPath $alvo) { [System.IO.File]::Replace($tmp, $alvo, $anterior) }
                else { Move-Item -LiteralPath $tmp -Destination $alvo }
                break
            } catch {
                $base = Get-ErroBase $_.Exception
                if ($t -lt 5 -and $base -is [System.IO.IOException]) { Start-Sleep -Milliseconds (500 * $t); continue }
                throw ('nao consegui trocar o initial.pak: ' + $base.Message)
            }
        }
        if (Test-Path -LiteralPath $anterior) { Remove-Item -LiteralPath $anterior -Force -ErrorAction SilentlyContinue }
    } finally {
        if (-not (Test-Path -LiteralPath $alvo) -and (Test-Path -LiteralPath $anterior)) { Move-Item -LiteralPath $anterior -Destination $alvo -Force }
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

function Test-Escrita([string]$pasta) {
    $teste = Join-Path $pasta ('.opmod-teste-' + [guid]::NewGuid().ToString('N'))
    try {
        [System.IO.File]::WriteAllText($teste, 'ok')
        Remove-Item -LiteralPath $teste -Force
        return $true
    } catch { return $false }
}

# Pede administrador uma vez, so para dar ao usuario atual permissao de gravar na pasta do jogo.
# Depois disso o modo Auto (que roda sem administrador, pela Steam) tambem consegue trocar o pak.
function Grant-PermissaoPasta([string]$pasta) {
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $alvo = $pasta.TrimEnd('\')
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    try {
        $p = Start-Process -FilePath $icacls -ArgumentList @(('"' + $alvo + '"'), '/grant', ('*' + $sid + ':(OI)(CI)M'), '/T', '/C', '/Q') -Verb RunAs -Wait -PassThru -WindowStyle Hidden
        Write-Log ('icacls terminou com codigo ' + $p.ExitCode)
    } catch { Write-Msg ('A permissao de administrador foi negada ou falhou: ' + $_.Exception.Message) 'Yellow' }
    return (Test-Escrita $pasta)
}

# Atualiza o initial.pak do jogo se preciso. Devolve 'ok', 'atualizado', 'mais-novo' ou 'precisa-vanilla'
function Update-InitialPak($jogo, [bool]$forcar) {
    $alvo = Join-Path $jogo.Cliente 'initial.pak'
    $estado = Get-Estado
    $versaoEstado = Get-Campo $estado 'Versao'
    if ($versaoEstado -and (Test-VersaoMaisNova $versaoEstado $VERSAO)) {
        Write-Msg ('O OP instalado e de uma versao mais nova do mod (v' + $versaoEstado + ') do que este script (v' + $VERSAO + '); nada a fazer.') 'Yellow'
        return 'mais-novo'
    }
    $shaAtual = Get-Sha256 $alvo
    if (-not $forcar -and (Get-Campo $estado 'ModdedSha256') -eq $shaAtual -and $versaoEstado -eq $VERSAO) {
        if ($jogo.BuildId -ne 'desconhecido' -and (Get-Campo $estado 'BuildId') -ne $jogo.BuildId) {
            $novo = [ordered]@{}
            foreach ($p in $estado.PSObject.Properties) { $novo[$p.Name] = $p.Value }
            $novo['BuildId'] = $jogo.BuildId
            Save-Estado $novo
        }
        Write-Msg ('initial.pak ja esta com o OP v' + $VERSAO + ' (build ' + $jogo.BuildId + ').') 'Green'
        return 'ok'
    }
    if (Test-JogoAberto) { throw 'o SnowRunner esta aberto; feche o jogo e rode de novo' }
    Import-Nucleo
    if (-not [SnowRunnerOpMod.Builder]::HasOpMarker($alvo)) {
        Write-Msg ('Pak original detectado (build ' + $jogo.BuildId + ').')
        $bk = Save-BackupVanilla $alvo $jogo.BuildId $shaAtual
        $vanilla = [pscustomobject]@{ Caminho = $bk; Sha = $shaAtual }
    } else {
        $vanilla = Find-VanillaValido $jogo.BuildId
        if (-not $vanilla) {
            Write-Msg 'O initial.pak do jogo ja tem um OP antigo e nao ha backup valido do original.' 'Yellow'
            return 'precisa-vanilla'
        }
        Write-Msg ('Usando o backup do pak original: ' + $vanilla.Caminho)
    }
    if (-not (Test-Escrita $jogo.Cliente)) { throw ('sem permissao de escrita em ' + $jogo.Cliente + '; rode o INSTALAR.bat') }
    Write-Msg 'Gerando o initial.pak OP a partir do pak original...'
    $g = Invoke-Gerar $vanilla.Caminho $alvo
    Install-Pak $g.Temporario $alvo
    $novoSha = Get-Sha256 $alvo
    Save-Estado ([ordered]@{
            Versao        = $VERSAO
            BuildId       = $jogo.BuildId
            Cliente       = $jogo.Cliente
            VanillaSha256 = $vanilla.Sha
            ModdedSha256  = $novoSha
            Backup        = $vanilla.Caminho
            AtualizadoEm  = (Get-Date).ToString('s')
        })
    Write-Msg ('initial.pak OP v' + $VERSAO + ' instalado.') 'Green'
    return 'atualizado'
}

# ============================================================================
# Mods do mod.io (injecao dos XMLs do modio_patch com o WinRAR)
# ============================================================================
function Find-WinRar {
    $cands = New-Object System.Collections.Generic.List[string]
    foreach ($k in @('HKLM:\SOFTWARE\WinRAR', 'HKLM:\SOFTWARE\WOW6432Node\WinRAR', 'HKCU:\SOFTWARE\WinRAR')) {
        try {
            $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
            foreach ($n in @('exe64', 'exe32')) { if ($p.PSObject.Properties[$n] -and $p.$n) { $cands.Add($p.$n) } }
        } catch { }
    }
    try {
        $ap = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\WinRAR.exe' -ErrorAction Stop).'(default)'
        if ($ap) { $cands.Add($ap.Trim('"')) }
    } catch { }
    $cands.Add((Join-Path $env:ProgramFiles 'WinRAR\WinRAR.exe'))
    if (${env:ProgramFiles(x86)}) { $cands.Add((Join-Path ${env:ProgramFiles(x86)} 'WinRAR\WinRAR.exe')) }
    foreach ($c in $cands) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
    return $null
}

function Find-PastaMods {
    $docs = New-Object System.Collections.Generic.List[string]
    try { $docs.Add([Environment]::GetFolderPath('MyDocuments')) } catch { }
    try {
        $p = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction Stop).Personal
        if ($p) { $docs.Add([Environment]::ExpandEnvironmentVariables($p)) }
    } catch { }
    foreach ($s in @('Documents', 'OneDrive\Documents', 'OneDrive\Documentos', 'Documentos')) { $docs.Add((Join-Path $env:USERPROFILE $s)) }
    Get-ChildItem -LiteralPath $env:USERPROFILE -Directory -Filter 'OneDrive*' -ErrorAction SilentlyContinue | ForEach-Object {
        $docs.Add((Join-Path $_.FullName 'Documents')); $docs.Add((Join-Path $_.FullName 'Documentos'))
    }
    foreach ($d in $docs) {
        if (-not $d) { continue }
        $m = Join-Path $d 'My Games\SnowRunner\base\Mods\.modio\mods'
        if (Test-Path -LiteralPath $m) { return $m }
    }
    return $null
}

function Install-ModsModio {
    $patch = Join-Path $SCRIPT_DIR 'modio_patch'
    if (-not (Test-Path -LiteralPath $patch)) { Write-Msg 'Pasta modio_patch nao encontrada; pulando os mods.' 'Yellow'; return }
    $mods = Find-PastaMods
    if (-not $mods) { Write-Msg 'Pasta de mods do mod.io nao encontrada; pulando os mods.' 'Yellow'; return }
    $winrar = Find-WinRar
    if (-not $winrar) { Write-Msg 'WinRAR nao encontrado; os mods do mod.io nao serao modificados (o initial.pak ja esta OK).' 'Yellow'; return }
    Write-Msg ('Pasta de mods: ' + $mods)
    $ok = 0; $pulados = 0; $erros = 0
    foreach ($mod in Get-ChildItem -LiteralPath $patch -Directory) {
        foreach ($pak in Get-ChildItem -LiteralPath $mod.FullName -Directory) {
            $alvo = Join-Path $mods ($mod.Name + '\' + $pak.Name + '.pak')
            if (-not (Test-Path -LiteralPath $alvo)) { $pulados++; continue }
            try {
                # ProcessStartInfo: o WorkingDirectory e literal (o Start-Process do PS 5.1 trata [ ] como curinga)
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $winrar
                $psi.Arguments = 'a -afzip -o+ -r -ibck "' + $alvo + '" *'
                $psi.WorkingDirectory = $pak.FullName
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true
                $p = [System.Diagnostics.Process]::Start($psi)
                $p.WaitForExit()
                if ($p.ExitCode -eq 0) { $ok++ } else { $erros++; Write-Msg ('    erro ' + $p.ExitCode + ' do WinRAR em ' + $pak.Name + '.pak') 'Red' }
            } catch { $erros++; Write-Msg ('    erro em ' + $pak.Name + '.pak: ' + $_.Exception.Message) 'Red' }
        }
    }
    Write-Msg ('Mods: ' + $ok + ' injetados, ' + $pulados + ' pulados (nao instalados), ' + $erros + ' com erro.')
}

# ============================================================================
# Atualizacao automatica pela opcao de inicializacao da Steam
# ============================================================================
function Get-VersaoScript([string]$arquivo) {
    try {
        $m = Select-String -LiteralPath $arquivo -Pattern '^\$VERSAO = ''([^'']+)''' | Select-Object -First 1
        if ($m) { return $m.Matches[0].Groups[1].Value }
    } catch { }
    return $null
}

function Install-Automatico {
    Initialize-Dados
    $destPs = Join-Path $Dados 'op_mod.ps1'
    if ($PSCommandPath -ne $destPs) {
        $vCopia = $null
        if (Test-Path -LiteralPath $destPs) { $vCopia = Get-VersaoScript $destPs }
        if ($vCopia -and (Test-VersaoMaisNova $vCopia $VERSAO)) { Write-Msg ('Mantendo o atualizador v' + $vCopia + ', que e mais novo.') }
        else { Copy-Item -LiteralPath $PSCommandPath -Destination $destPs -Force }
    }
    $cmd = Join-Path $Dados 'iniciar.cmd'
    $conteudo = @(
        '@echo off',
        'setlocal EnableExtensions DisableDelayedExpansion',
        'rem SnowRunner OP Mod: refaz o initial.pak OP se a Steam atualizou o jogo e depois abre o jogo.',
        'rem A opcao de inicializacao do SnowRunner na Steam aponta para este arquivo: nao apague esta pasta.',
        '"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Minimized -File "%~dp0op_mod.ps1" -Modo Auto -Silencioso -Dados "%~dp0." -Exe "%~1"',
        'rem abre o jogo e fecha esta janela; a Steam continua acompanhando o processo do jogo',
        'if "%~1"=="" exit /b 0',
        'start "" %*',
        'exit /b 0'
    )
    Set-Content -LiteralPath $cmd -Value $conteudo -Encoding ASCII
    $r = 'erro'
    try { $r = Set-OpcaoSteam $cmd $true $true } catch { Write-Msg ('Nao consegui configurar a Steam sozinho: ' + $_.Exception.Message) 'Yellow' }
    if ($r -eq 'feito' -or $r -eq 'ok') {
        Write-Msg 'Atualizacao automatica ativada: quando a Steam atualizar o jogo, o OP e refeito antes de ele abrir.' 'Green'
        return
    }
    # plano B: instrucao manual
    $opcao = '"' + $cmd + '" %command%'
    try { Set-Clipboard -Value $opcao } catch { }
    Write-Msg ''
    Write-Msg 'Para ativar a atualizacao automatica falta 1 passo na Steam (so uma vez):' 'Cyan'
    Write-Msg '  Biblioteca > SnowRunner (botao direito) > Propriedades > Geral > Opcoes de inicializacao'
    Write-Msg '  Cole o texto abaixo (ja esta na area de transferencia):'
    Write-Msg ('  ' + $opcao) 'White'
}

# ============================================================================
# Modos
# ============================================================================
function Invoke-ModoAuto {
    if (Get-Campo (Get-Estado) 'Desativado') {
        Write-Msg 'A atualizacao automatica esta desligada (RESTAURAR). Para voltar o OP, rode o INSTALAR.bat.' 'Yellow'
        return 0
    }
    $jogo = Find-Jogo
    if (-not $jogo) { Write-Msg 'Nao encontrei o SnowRunner.' 'Yellow'; return 0 }
    $r = Update-InitialPak $jogo $false
    if ($r -eq 'precisa-vanilla') {
        $m = 'Para refazer o OP e preciso o initial.pak original: na Steam, SnowRunner > Propriedades > Arquivos instalados > Verificar integridade dos arquivos, e abra o jogo de novo.'
        Write-Msg $m 'Yellow'
        Write-UltimoErro $m
        return 2
    }
    Clear-UltimoErro
    return 0
}

function Invoke-ModoInstalar {
    Write-Host '============================================================' -ForegroundColor Green
    Write-Host ('  SNOWRUNNER OP MOD v' + $VERSAO + ' - INSTALADOR') -ForegroundColor Green
    Write-Host '============================================================' -ForegroundColor Green
    $jogo = Find-Jogo
    if (-not $jogo) {
        if ($Sim -or $Silencioso) { Write-Msg 'Nao encontrei o SnowRunner. Rode de novo com -Cliente <pasta preload\paks\client>.' 'Red'; return 1 }
        Write-Host 'Nao encontrei o SnowRunner automaticamente.' -ForegroundColor Yellow
        $p = Resolve-PastaCliente (Read-Host 'Cole o caminho da pasta do SnowRunner (ou da pasta preload\paks\client)')
        if (-not $p) { Write-Host 'initial.pak nao encontrado nesse caminho.' -ForegroundColor Red; return 1 }
        $script:Cliente = $p
        $jogo = Find-Jogo
    }
    Write-Msg ('Pasta do jogo:  ' + $jogo.Cliente)
    Write-Msg ('Versao (build): ' + $jogo.BuildId)
    Write-Host ''
    Write-Host 'Isso vai:'
    $passos = @('Guardar um backup do initial.pak original', 'Gerar o initial.pak OP a partir do pak do SEU jogo e instalar')
    if (-not $SemMods) { $passos += 'Injetar os XMLs OP nos mods do mod.io que voce tiver' }
    if (-not $SemAuto) { $passos += 'Ativar a atualizacao automatica (se a Steam estiver aberta, ela fecha e abre de novo sozinha)' }
    for ($k = 0; $k -lt $passos.Count; $k++) { Write-Host ('  ' + ($k + 1) + '. ' + $passos[$k]) }
    Write-Host ''
    if (-not (Read-Sim 'Continuar?')) { Write-Host 'Cancelado.'; return 0 }
    if (Test-JogoAberto) { Write-Msg 'Feche o SnowRunner antes de continuar.' 'Red'; return 1 }
    if (-not (Test-Escrita $jogo.Cliente)) {
        Write-Msg 'O seu usuario nao pode gravar na pasta do jogo. Vou pedir permissao de administrador uma vez, so para liberar essa pasta.' 'Yellow'
        if (-not (Grant-PermissaoPasta $jogo.Cliente)) { Write-Msg 'Nao consegui liberar a pasta do jogo.' 'Red'; return 1 }
    }

    Write-Host ''
    Write-Host '[1/3] initial.pak' -ForegroundColor Cyan
    $r = Update-InitialPak $jogo $false
    if ($r -eq 'mais-novo') { Write-Msg 'Ja existe uma versao mais nova do mod instalada; nada foi alterado.' 'Yellow'; return 0 }
    if ($r -eq 'precisa-vanilla') {
        $pronto = Join-Path $SCRIPT_DIR 'initial.pak'
        $info = Join-Path $SCRIPT_DIR 'initial.pak.json'
        $usouPronto = $false
        if ((Test-Path -LiteralPath $pronto) -and (Test-Path -LiteralPath $info)) {
            $meta = Get-Content -LiteralPath $info -Raw | ConvertFrom-Json
            $metaBuild = Get-Campo $meta 'BuildId'
            $metaSha = Get-Campo $meta 'Sha256'
            if ($metaBuild -and $metaBuild -eq $jogo.BuildId -and (Get-Sha256 $pronto) -eq $metaSha) {
                Write-Msg ('O initial.pak que acompanha o mod foi gerado para esta mesma versao (build ' + $metaBuild + '); instalando ele.')
                $tmp = Join-Path $jogo.Cliente 'initial.pak.opmod-novo'
                Copy-Item -LiteralPath $pronto -Destination $tmp -Force
                Install-Pak $tmp (Join-Path $jogo.Cliente 'initial.pak')
                Save-Estado ([ordered]@{ Versao = $VERSAO; BuildId = $jogo.BuildId; Cliente = $jogo.Cliente; VanillaSha256 = (Get-Campo $meta 'VanillaSha256'); ModdedSha256 = $metaSha; Backup = $null; AtualizadoEm = (Get-Date).ToString('s') })
                $usouPronto = $true
            }
        }
        if (-not $usouPronto) {
            Write-Host ''
            Write-Msg 'Para gerar o OP desta versao e preciso o initial.pak original.' 'Yellow'
            Write-Msg 'Na Steam: SnowRunner > Propriedades > Arquivos instalados > Verificar integridade dos arquivos.'
            Write-Msg 'Quando terminar, rode o INSTALAR.bat de novo.'
            if (-not $Sim -and (Read-Sim 'Abrir a verificacao da Steam agora?')) { Start-Process ('steam://validate/' + $APPID) }
            return 2
        }
    }

    Write-Host ''
    Write-Host '[2/3] Mods do mod.io' -ForegroundColor Cyan
    if ($SemMods) { Write-Host 'Pulado (-SemMods).' }
    else {
        try { Install-ModsModio } catch { Write-Msg ('Erro nos mods do mod.io: ' + $_.Exception.Message) 'Red' }
    }

    Write-Host ''
    Write-Host '[3/3] Atualizacao automatica' -ForegroundColor Cyan
    if ($SemAuto) {
        # se ja existia a copia usada pela Steam, atualiza ela para esta versao (sem rebaixar uma mais nova)
        $copia = Join-Path $Dados 'op_mod.ps1'
        if ((Test-Path -LiteralPath $copia) -and $PSCommandPath -ne $copia) {
            $vCopia = Get-VersaoScript $copia
            if (-not ($vCopia -and (Test-VersaoMaisNova $vCopia $VERSAO))) { Copy-Item -LiteralPath $PSCommandPath -Destination $copia -Force }
        }
        Write-Host 'Pulado (-SemAuto). Depois de cada atualizacao do jogo, rode o ATUALIZAR.bat.'
    } else { Install-Automatico }

    Write-Host ''
    Write-Msg 'INSTALACAO COMPLETA! Pode abrir o SnowRunner.' 'Green'
    return 0
}

function Invoke-ModoGerar {
    if (-not $Saida) { $script:Saida = Join-Path $SCRIPT_DIR 'initial.pak' }
    $saidaAbs = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Saida)
    Import-Nucleo
    $jogo = Find-Jogo
    $origem = $Vanilla
    $bid = $BuildId
    if (-not $bid -and $jogo) { $bid = $jogo.BuildId }
    if (-not $bid) { $bid = 'desconhecido' }
    if (-not $origem) {
        if ($jogo -and -not [SnowRunnerOpMod.Builder]::HasOpMarker((Join-Path $jogo.Cliente 'initial.pak'))) {
            $origem = Join-Path $jogo.Cliente 'initial.pak'
        } else {
            $v = Find-VanillaValido $bid
            if ($v) { $origem = $v.Caminho }
        }
    }
    if (-not $origem) { Write-Msg 'Nao achei um initial.pak original. Use -Vanilla <arquivo> ou verifique os arquivos na Steam.' 'Red'; return 1 }
    $origemAbs = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($origem)
    if ($origemAbs -eq $saidaAbs) { Write-Msg 'A saida nao pode ser o mesmo arquivo da origem.' 'Red'; return 1 }
    if ([SnowRunnerOpMod.Builder]::HasOpMarker($origemAbs)) { Write-Msg ('O pak de origem ja tem OP aplicado: ' + $origemAbs) 'Red'; return 1 }
    $erroZip = [SnowRunnerOpMod.Builder]::ValidateZip($origemAbs)
    if ($erroZip) { Write-Msg ('O pak de origem esta corrompido: ' + $erroZip) 'Red'; return 1 }
    $dirSaida = [System.IO.Path]::GetDirectoryName($saidaAbs)
    if (-not (Test-Path -LiteralPath $dirSaida)) { New-Item -ItemType Directory -Force -Path $dirSaida | Out-Null }
    $shaOrigem = Get-Sha256 $origemAbs
    Write-Msg ('Origem: ' + $origemAbs + ' (build ' + $bid + ')')
    $g = Invoke-Gerar $origemAbs $saidaAbs
    if (Test-Path -LiteralPath $saidaAbs) { [System.IO.File]::Replace($g.Temporario, $saidaAbs, [NullString]::Value) }
    else { Move-Item -LiteralPath $g.Temporario -Destination $saidaAbs }
    $contagens = [ordered]@{}
    foreach ($k in ($g.Resultado.Counts.Keys | Sort-Object)) { $contagens[$k] = $g.Resultado.Counts[$k] }
    $meta = [ordered]@{
        Versao        = $VERSAO
        BuildId       = $bid
        VanillaSha256 = $shaOrigem
        Sha256        = (Get-Sha256 $saidaAbs)
        Arquivos      = $g.Resultado.Entries
        Modificados   = $g.Resultado.Modified
        Contagens     = $contagens
        GeradoEm      = (Get-Date).ToString('s')
    }
    $meta | ConvertTo-Json | Set-Content -LiteralPath ($saidaAbs + '.json') -Encoding UTF8
    Write-Msg ('Gerado: ' + $saidaAbs) 'Green'
    return 0
}

function Invoke-ModoRestaurar {
    $jogo = Find-Jogo
    # desliga o Auto antes de qualquer coisa: assim a restauracao vale mesmo se algo abaixo falhar
    Save-Desativado $jogo
    $wrapper = Join-Path $Dados 'iniciar.cmd'
    if (-not $jogo) {
        Write-Msg 'Nao encontrei o SnowRunner. A atualizacao automatica foi desligada.' 'Yellow'
        return 1
    }
    if (Test-JogoAberto) { Write-Msg 'Feche o SnowRunner e rode de novo. A atualizacao automatica ja foi desligada.' 'Red'; return 1 }
    Import-Nucleo
    $alvo = Join-Path $jogo.Cliente 'initial.pak'
    $codigoRet = 0
    if (-not [SnowRunnerOpMod.Builder]::HasOpMarker($alvo)) {
        Write-Msg 'O initial.pak do jogo ja e o original.' 'Green'
    } else {
        $v = Find-VanillaValido $jogo.BuildId
        if ($v) {
            $tmp = $alvo + '.opmod-novo'
            Copy-Item -LiteralPath $v.Caminho -Destination $tmp -Force
            if ((Get-Sha256 $tmp) -ne $v.Sha) { Remove-Item -LiteralPath $tmp -Force; throw 'a copia do backup nao confere' }
            Install-Pak $tmp $alvo
            Write-Msg 'initial.pak original restaurado.' 'Green'
        } else {
            Write-Msg 'Nao ha backup valido do pak original. Na Steam: SnowRunner > Propriedades > Arquivos instalados > Verificar integridade dos arquivos.' 'Yellow'
            Write-Msg 'A atualizacao automatica ja foi desligada, entao o OP nao volta depois disso.'
            $codigoRet = 2
        }
    }
    $r = 'erro'
    try { $r = Set-OpcaoSteam $wrapper $false $false } catch { Write-Log ('nao tirei a opcao da Steam: ' + $_.Exception.Message) }
    if ($r -eq 'feito') { Write-Msg 'Opcao de inicializacao do SnowRunner na Steam removida.' }
    elseif ($r -ne 'ok') { Write-Msg 'A opcao de inicializacao na Steam ficou como estava (ela nao faz mais nada). Para voltar o OP, rode o INSTALAR.bat.' }
    Write-Msg 'Atualizacao automatica desligada. Para voltar o OP, rode o INSTALAR.bat.'
    return $codigoRet
}

function Invoke-ModoStatus {
    Import-Nucleo
    $jogo = Find-Jogo
    if (-not $jogo) { Write-Host 'Jogo nao encontrado.'; return 1 }
    $alvo = Join-Path $jogo.Cliente 'initial.pak'
    $estado = Get-Estado
    $sha = Get-Sha256 $alvo
    Write-Host ('Pasta do jogo: ' + $jogo.Cliente)
    Write-Host ('Build:         ' + $jogo.BuildId)
    Write-Host ('initial.pak:   ' + $sha)
    Write-Host ('OP aplicado:   ' + [SnowRunnerOpMod.Builder]::HasOpMarker($alvo))
    if ($estado) {
        Write-Host ('Estado:        v' + (Get-Campo $estado 'Versao') + ', build ' + (Get-Campo $estado 'BuildId') + ', atualizado em ' + (Get-Campo $estado 'AtualizadoEm'))
        Write-Host ('Auto ativo:    ' + (-not (Get-Campo $estado 'Desativado')))
        Write-Host ('Em dia:        ' + ((Get-Campo $estado 'ModdedSha256') -eq $sha -and (Get-Campo $estado 'Versao') -eq $VERSAO))
    } else { Write-Host 'Estado:        nenhum (o mod ainda nao foi instalado por este script)' }
    $bks = @(Get-BackupsVanilla 'initial_vanilla_*.pak')
    Write-Host ('Backups:       ' + $bks.Count)
    $ue = Join-Path $Dados 'ultimo_erro.txt'
    if (Test-Path -LiteralPath $ue) { Write-Host ('Ultimo erro:   ' + (Get-Content -LiteralPath $ue -Raw -Encoding UTF8).Trim()) }
    return 0
}

# ============================================================================
# Execucao
# ============================================================================
$codigo = 0
try {
    if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
        throw ('o Windows esta rodando o PowerShell em modo restrito (' + $ExecutionContext.SessionState.LanguageMode + ') e o mod nao consegue rodar assim')
    }
    # chamado pela Steam: o 1o argumento do %command% e o SnowRunner.exe; usa a instalacao que esta sendo aberta
    if ($Exe -and -not $Cliente) {
        try {
            $dirExe = [System.IO.Path]::GetDirectoryName($Exe.Trim('"'))
            $cand = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($dirExe, '..\..\preload\paks\client'))
            if (Test-Path -LiteralPath (Join-Path $cand 'initial.pak')) { $Cliente = $cand }
        } catch { }
    }
    switch ($Modo) {
        'Auto' { $codigo = Invoke-ModoAuto }
        'Instalar' { $codigo = Invoke-ModoInstalar }
        'Gerar' { $codigo = Invoke-ModoGerar }
        'Restaurar' { $codigo = Invoke-ModoRestaurar }
        'Status' { $codigo = Invoke-ModoStatus }
    }
} catch {
    Write-Log ('ERRO: ' + $_.Exception.Message)
    if ($Modo -eq 'Auto') { Write-UltimoErro $_.Exception.Message }
    if (-not $Silencioso) { Write-Host ('ERRO: ' + $_.Exception.Message) -ForegroundColor Red }
    $codigo = 1
}
if ($Modo -eq 'Auto') { exit 0 }
exit $codigo
