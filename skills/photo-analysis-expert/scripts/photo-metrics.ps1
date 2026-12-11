# photo-metrics.ps1 - Medicion objetiva de una fotografia renderizada (JSON, esquema v2).
# Mismos algoritmos y esquema que photo-metrics.py. Solo Windows: usa System.Drawing (GDI+),
# que desde .NET 6 no funciona en macOS ni Linux; alli usa photo-metrics.py.
#
# Uso:
#   powershell -ExecutionPolicy Bypass -File scripts\photo-metrics.ps1 -Path foto.jpg -Pretty
#   pwsh -File scripts/photo-metrics.ps1 -Path foto.jpg
#
# No lee RAW ni HEIC: exporta antes una copia JPEG o TIFF de 8 bits (sRGB).
# El nucleo esta en C# (Add-Type) para recorrer millones de pixeles en poco tiempo.

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [int]$MaxSide = 2000,
    [switch]$Pretty
)

$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture

function Write-Fail([string]$Message, [string]$Hint) {
    $o = [ordered]@{ schema_version = 2; error = $Message }
    if ($Hint) { $o['hint'] = $Hint }
    Write-Output ($o | ConvertTo-Json -Compress)
    exit 1
}

if ($PSVersionTable.PSEdition -eq 'Core' -and -not $IsWindows) {
    Write-Fail 'photo-metrics.ps1 necesita System.Drawing (GDI+), disponible solo en Windows.' 'Usa scripts/photo-metrics.py (Python 3 + Pillow + NumPy).'
}
if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { Write-Fail "Archivo no encontrado: $Path" '' }

$full = (Resolve-Path -LiteralPath $Path).Path
$ext = [IO.Path]::GetExtension($full).ToLowerInvariant()
$rawExt = @('.cr2','.cr3','.crw','.nef','.nrw','.arw','.srf','.sr2','.raf','.orf','.rw2','.rwl','.pef','.dng','.srw','.3fr','.fff','.iiq','.x3f','.erf','.kdc','.dcr','.mrw','.mos','.raw')
if ($rawExt -contains $ext) {
    Write-Fail "Archivo RAW ($ext): no se mide directamente." 'Exporta una copia JPEG sRGB (calidad 95+) o TIFF de 8 bits y mide esa. Las cifras describiran ese render, no los datos del sensor.'
}
if (@('.heic', '.heif', '.avif') -contains $ext) {
    Write-Fail "Formato $ext no soportado por GDI+." 'Exporta a JPEG, o usa photo-metrics.py con pillow-heif.'
}

Add-Type -AssemblyName System.Drawing

$cs = @'
using System;
using System.Collections.Generic;

public static class PhotoMetricsV2
{
    public sealed class Result
    {
        public int Step, Tiles, TileSize;
        public long N, ClipAll, ClipR, ClipG, ClipB, BlackAll, RefN, LumSamples, ShadowSamples;
        public long[] Hist = new long[256];
        public double MeanL, StdL, MeanR, MeanG, MeanB, StdR, StdG, StdB;
        public bool RefBright;
        public double RefR, RefG, RefB, RefL;
        public double LumSigma = -1, ChromaSigma = -1, ShadowSigma = -1, EdgeEnergy;
    }

    static double Luma(double r, double g, double b) { return 0.2126 * r + 0.7152 * g + 0.0722 * b; }

    static double Std(double mean, double sumSq, long n) { return Math.Sqrt(Math.Max(0.0, sumSq / n - mean * mean)); }

    static int[] Origins(int size, int tile, int count)
    {
        int[] o = new int[count];
        if (count <= 1) { o[0] = Math.Max(0, (size - tile) / 2); return o; }
        for (int k = 0; k < count; k++) o[k] = (int)Math.Round(k * (size - tile) / (double)(count - 1));
        return o;
    }

    static double Kern(double[] a, int c, int t)
    {
        return a[c - t - 1] - 2 * a[c - t] + a[c - t + 1]
             - 2 * a[c - 1] + 4 * a[c] - 2 * a[c + 1]
             + a[c + t - 1] - 2 * a[c + t] + a[c + t + 1];
    }

    static double Sigma(List<double> v)
    {
        if (v.Count < 2000) return -1;
        double[] s = v.ToArray();
        Array.Sort(s);
        int m = s.Length / 2;
        double med = (s.Length % 2 == 1) ? s[m] : 0.5 * (s[m - 1] + s[m]);
        return med / (0.6745 * 6.0);
    }

    // px: bytes Format24bppRgb (orden B, G, R por pixel); stride en bytes.
    public static Result Analyze(byte[] px, int w, int h, int stride, int maxSide)
    {
        Result res = new Result();
        int step = Math.Max(1, (int)Math.Ceiling(Math.Max(w, h) / (double)maxSide));
        res.Step = step;
        double sR = 0, sG = 0, sB = 0, sL = 0, qR = 0, qG = 0, qB = 0, qL = 0;
        long n = 0;
        long[] cnt = new long[256];
        double[] bR = new double[256], bG = new double[256], bB = new double[256];

        for (int y = 0; y < h; y += step)
        {
            int row = y * stride;
            for (int x = 0; x < w; x += step)
            {
                int i = row + x * 3;
                int b = px[i], g = px[i + 1], r = px[i + 2];
                double l = Luma(r, g, b);
                int lb = (int)Math.Round(l);
                if (lb > 255) lb = 255;
                res.Hist[lb]++;
                sR += r; sG += g; sB += b; sL += l;
                qR += r * r; qG += g * g; qB += b * b; qL += l * l;
                n++;
                int mx = Math.Max(r, Math.Max(g, b)), mn = Math.Min(r, Math.Min(g, b));
                if (mn >= 254) res.ClipAll++;
                if (r >= 254) res.ClipR++;
                if (g >= 254) res.ClipG++;
                if (b >= 254) res.ClipB++;
                if (mx <= 1) res.BlackAll++;
                if (mx < 250) { cnt[lb]++; bR[lb] += r; bG[lb] += g; bB[lb] += b; }
            }
        }
        res.N = n;
        res.MeanR = sR / n; res.MeanG = sG / n; res.MeanB = sB / n; res.MeanL = sL / n;
        res.StdR = Std(res.MeanR, qR, n); res.StdG = Std(res.MeanG, qG, n);
        res.StdB = Std(res.MeanB, qB, n); res.StdL = Std(res.MeanL, qL, n);

        long totalU = 0;
        for (int k = 0; k < 256; k++) totalU += cnt[k];
        long need = Math.Max(1L, (long)Math.Ceiling(0.05 * totalU));
        long acc = 0; double aR = 0, aG = 0, aB = 0, aL = 0;
        for (int k = 255; k >= 0; k--)
        {
            if (cnt[k] == 0) continue;
            acc += cnt[k]; aR += bR[k]; aG += bG[k]; aB += bB[k]; aL += (double)k * cnt[k];
            if (acc >= need) break;
        }
        if (acc >= 200)
        {
            res.RefBright = true; res.RefN = acc;
            res.RefR = aR / acc; res.RefG = aG / acc; res.RefB = aB / acc; res.RefL = aL / acc;
        }
        else
        {
            res.RefBright = false; res.RefN = n;
            res.RefR = res.MeanR; res.RefG = res.MeanG; res.RefB = res.MeanB; res.RefL = res.MeanL;
        }

        int t = Math.Min(128, Math.Min(w, h));
        res.TileSize = t;
        List<double> lumV = new List<double>(), chrV = new List<double>(), shdV = new List<double>();
        double gradSum = 0; long gradN = 0; int tiles = 0;
        if (t >= 16)
        {
            int ny = Math.Max(1, Math.Min(6, h / t)), nx = Math.Max(1, Math.Min(6, w / t));
            int[] ys = Origins(h, t, ny), xs = Origins(w, t, nx);
            double[] L = new double[t * t], C = new double[t * t];
            double inv = 1.0 / Math.Sqrt(2.0);
            foreach (int y0 in ys)
            {
                foreach (int x0 in xs)
                {
                    for (int yy = 0; yy < t; yy++)
                    {
                        int row = (y0 + yy) * stride;
                        for (int xx = 0; xx < t; xx++)
                        {
                            int i = row + (x0 + xx) * 3;
                            double b = px[i], g = px[i + 1], r = px[i + 2];
                            L[yy * t + xx] = Luma(r, g, b);
                            C[yy * t + xx] = (b - r) * inv;
                        }
                    }
                    for (int yy = 1; yy < t - 1; yy++)
                    {
                        for (int xx = 1; xx < t - 1; xx++)
                        {
                            int c = yy * t + xx;
                            double lc = L[c], nmin = lc, nmax = lc;
                            for (int dy = -1; dy <= 1; dy++)
                            {
                                for (int dx = -1; dx <= 1; dx++)
                                {
                                    double v = L[c + dy * t + dx];
                                    if (v < nmin) nmin = v;
                                    if (v > nmax) nmax = v;
                                }
                            }
                            bool mid = lc >= 40 && lc <= 210 && nmin >= 20 && nmax <= 235;
                            bool shd = lc >= 8 && lc <= 40 && nmin >= 2 && nmax <= 60;
                            if (mid)
                            {
                                lumV.Add(Math.Abs(Kern(L, c, t)));
                                chrV.Add(Math.Abs(Kern(C, c, t)));
                            }
                            else if (shd)
                            {
                                shdV.Add(Math.Abs(Kern(L, c, t)));
                            }
                        }
                    }
                    for (int yy = 0; yy < t; yy++)
                    {
                        for (int xx = 0; xx < t; xx++)
                        {
                            int c = yy * t + xx;
                            if (xx < t - 1) { gradSum += Math.Abs(L[c + 1] - L[c]); gradN++; }
                            if (yy < t - 1) { gradSum += Math.Abs(L[c + t] - L[c]); gradN++; }
                        }
                    }
                    tiles++;
                }
            }
        }
        res.Tiles = tiles;
        res.EdgeEnergy = gradN > 0 ? gradSum / gradN : 0.0;
        res.LumSamples = lumV.Count; res.ShadowSamples = shdV.Count;
        res.LumSigma = Sigma(lumV); res.ChromaSigma = Sigma(chrV); res.ShadowSigma = Sigma(shdV);
        return res;
    }
}
'@
if (-not ('PhotoMetricsV2' -as [type])) { Add-Type -TypeDefinition $cs -Language CSharp }

function Get-ExifInfo([System.Drawing.Image]$Img) {
    $ids = @($Img.PropertyIdList)
    if ($ids.Count -eq 0) {
        return [ordered]@{ available = $false; reason = 'el archivo no contiene EXIF (habitual en PNG, capturas y exportaciones sin metadatos)' }
    }
    function Get-Prop([int]$Id) { if ($ids -contains $Id) { return $Img.GetPropertyItem($Id) } else { return $null } }
    function Get-Rational($P) {
        if ($null -eq $P -or $P.Value.Length -lt 8) { return $null }
        $num = [BitConverter]::ToUInt32($P.Value, 0); $den = [BitConverter]::ToUInt32($P.Value, 4)
        if ($den -eq 0) { return $null }
        return [double]$num / [double]$den
    }
    function Get-Text($P) {
        if ($null -eq $P) { return $null }
        $t = [Text.Encoding]::ASCII.GetString($P.Value).Trim([char]0).Trim()
        if ($t) { return $t } else { return $null }
    }
    $iso = $null
    $pIso = Get-Prop 0x8827
    if ($pIso) {
        if ($pIso.Type -eq 4) { $iso = [int][BitConverter]::ToUInt32($pIso.Value, 0) } else { $iso = [int][BitConverter]::ToUInt16($pIso.Value, 0) }
    }
    $et = Get-Rational (Get-Prop 0x829A)
    $fn = Get-Rational (Get-Prop 0x829D)
    $fl = Get-Rational (Get-Prop 0x920A)
    $flash = $null
    $pFlash = Get-Prop 0x9209
    if ($pFlash) { $flash = [bool]([BitConverter]::ToUInt16($pFlash.Value, 0) -band 1) }
    $shutter = $null
    if ($et) {
        if ($et -lt 1) { $shutter = '1/' + [Math]::Round(1.0 / $et) }
        else { $shutter = [string]::Format($inv, '{0:0.0} s', $et) }
    }
    $fnR = $null; if ($fn) { $fnR = [Math]::Round($fn, 1) }
    $flR = $null; if ($fl) { $flR = [Math]::Round($fl, 1) }
    $available = [bool]($iso -or $et -or $fn -or $fl)
    $info = [ordered]@{
        available       = $available
        iso             = $iso
        exposure_time   = $shutter
        f_number        = $fnR
        focal_length_mm = $flR
        flash_fired     = $flash
        make            = (Get-Text (Get-Prop 0x010F))
        model           = (Get-Text (Get-Prop 0x0110))
        lens            = (Get-Text (Get-Prop 0xA434))
    }
    if (-not $available) { $info['reason'] = 'hay metadatos pero sin datos de exposicion' }
    return $info
}

try { $src = [System.Drawing.Image]::FromFile($full) }
catch { Write-Fail ('No se pudo abrir la imagen: ' + $_.Exception.Message) 'Exporta a JPEG, PNG o TIFF de 8 bits.' }

$warnings = New-Object 'System.Collections.Generic.List[string]'
if ($src.PixelFormat.ToString() -match '48bpp|64bpp') {
    $warnings.Add('imagen de 16 bits por canal: GDI+ la trata como lineal y puede aclararla; exporta a 8 bits para medir con fiabilidad')
}
$exif = Get-ExifInfo $src
$icc = $null
if (@($src.PropertyIdList) -contains 0x8773) { $icc = 'presente' }
$fmt = $ext.TrimStart('.').ToUpperInvariant()
if ($fmt -eq 'JPG') { $fmt = 'JPEG' }
if ($fmt -eq 'TIF') { $fmt = 'TIFF' }

$w = $src.Width; $h = $src.Height
$bmp = New-Object System.Drawing.Bitmap($w, $h, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$gfx = [System.Drawing.Graphics]::FromImage($bmp)
$gfx.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
$gfx.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$gfx.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
$gfx.DrawImage($src, 0, 0, $w, $h)
$gfx.Dispose(); $src.Dispose()
$rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
$data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$stride = $data.Stride
$bytes = New-Object byte[] ($stride * $h)
[System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $bytes, 0, $bytes.Length)
$bmp.UnlockBits($data); $bmp.Dispose()

$res = [PhotoMetricsV2]::Analyze($bytes, $w, $h, $stride, [Math]::Max(64, $MaxSide))
$n = [double]$res.N
$hist = $res.Hist

function Get-Pct([double]$Count) { return [Math]::Round(100.0 * $Count / $n, 2) }
function Get-HistSum([int]$A, [int]$B) { $s = 0L; for ($i = $A; $i -le $B; $i++) { $s += $hist[$i] }; return $s }
function Get-Percentile([double]$P) {
    $target = [Math]::Floor($P * $n); $cum = 0L
    for ($i = 0; $i -lt 256; $i++) { $cum += $hist[$i]; if ($cum -gt $target) { return [double]$i } }
    return 255.0
}
function Get-Dir([double]$X) { if ($X -gt 0.03) { return 1 } elseif ($X -lt -0.03) { return -1 } else { return 0 } }
function Get-Ratios([double]$Rv, [double]$Gv, [double]$Bv) {
    $rg = 1.0; $bg = 1.0; $gd = 1.0
    if ($Gv -gt 0) { $rg = $Rv / $Gv; $bg = $Bv / $Gv }
    if (($Rv + $Bv) -gt 0) { $gd = (2.0 * $Gv) / ($Rv + $Bv) }
    return , @($rg, $bg, $gd)
}
function Round-OrNull([double]$V, [int]$D) { if ($V -lt 0) { return $null } else { return [Math]::Round($V, $D) } }

$meanL = $res.MeanL; $stdL = $res.StdL
$p1 = Get-Percentile 0.01; $p5 = Get-Percentile 0.05; $p50 = Get-Percentile 0.50
$p95 = Get-Percentile 0.95; $p99 = Get-Percentile 0.99
$clipAll = Get-Pct $res.ClipAll
$blown = Get-Pct (Get-HistSum 250 255); $nearBlow = Get-Pct (Get-HistSum 240 255)
$crushed = Get-Pct (Get-HistSum 0 5); $nearBlack = Get-Pct (Get-HistSum 0 15)
$tonal = $p99 - $p5

if ($meanL -lt 55 -and $p95 -lt 150) { $expHint = 'underexposed' }
elseif ($clipAll -gt 3 -and $p5 -lt 30) { $expHint = 'dynamic_range_exceeded' }
elseif (($blown -gt 2 -or $clipAll -gt 2) -and $meanL -gt 170) { $expHint = 'overexposed_clipped' }
elseif ($clipAll -gt 3) { $expHint = 'clipped_highlights' }
elseif ($meanL -lt 70) { $expHint = 'dark' }
elseif ($meanL -gt 200 -and $nearBlow -gt 15) { $expHint = 'bright_washed_out' }
else { $expHint = 'normal_range' }

if ($tonal -lt 110 -and $stdL -lt 30 -and $nearBlack -lt 2 -and $nearBlow -lt 2) { $conHint = 'low_contrast_flat' }
elseif ($tonal -gt 190 -and $stdL -gt 55) { $conHint = 'high_contrast' }
else { $conHint = 'normal' }

$ref = Get-Ratios $res.RefR $res.RefG $res.RefB
$gw = Get-Ratios $res.MeanR $res.MeanG $res.MeanB
$cast = $ref[0] - $ref[1]; $gwCast = $gw[0] - $gw[1]
$dCast = Get-Dir $cast; $dGw = Get-Dir $gwCast
$agree = ($dCast -eq $dGw)
if ($res.RefBright -and $res.RefN -ge 500 -and $res.RefL -ge 150 -and $agree) { $conf = 'high' }
elseif ($res.RefBright -and $res.RefL -ge 100 -and ($agree -or $dCast -eq 0 -or $dGw -eq 0)) { $conf = 'medium' }
else { $conf = 'low' }
if ($cast -gt 0.06) { $tempHint = 'warm_decrease_temperature' } elseif ($cast -lt -0.06) { $tempHint = 'cool_increase_temperature' } else { $tempHint = 'neutral' }
if ($ref[2] -gt 1.08) { $tintHint = 'green_increase_tint' } elseif ($ref[2] -lt 0.92) { $tintHint = 'magenta_decrease_tint' } else { $tintHint = 'neutral' }
$ac = [Math]::Abs($cast)
if ($ac -lt 0.06) { $sev = 'neutral' } elseif ($ac -lt 0.15) { $sev = 'leve' } elseif ($ac -lt 0.35) { $sev = 'moderada' } else { $sev = 'fuerte' }
if ($res.RefBright) { $refMethod = 'bright_pixels_top5pct_unclipped' } else { $refMethod = 'gray_world (pocos pixeles claros sin saturar)' }

$ratio = $null
if ($res.LumSigma -gt 0 -and $res.ChromaSigma -ge 0) { $ratio = [Math]::Round($res.ChromaSigma / $res.LumSigma, 2) }
$level = $null
if ($res.LumSigma -ge 0) {
    if ($res.LumSigma -lt 2) { $level = 'limpio' } elseif ($res.LumSigma -lt 5) { $level = 'grano_fino' } elseif ($res.LumSigma -lt 10) { $level = 'visible' } else { $level = 'fuerte' }
}
$sharpNote = 'solo comparativo entre fotos del mismo sensor y tamano; no sustituye mirar al 100%'
if ($res.LumSigma -gt 5) { $sharpNote = [string]::Format($inv, 'ALERTA: ruido alto (sigma {0:0.0}) infla la energia de bordes', $res.LumSigma) }

$bins = New-Object 'System.Collections.Generic.List[double]'
for ($k = 0; $k -lt 32; $k++) { $bins.Add([Math]::Round(100.0 * (Get-HistSum ($k * 8) ($k * 8 + 7)) / $n, 3)) }
$chAt = [string]::Format($inv, 'R={0}% G={1}% B={2}%', (Get-Pct $res.ClipR), (Get-Pct $res.ClipG), (Get-Pct $res.ClipB))

$out = [ordered]@{
    schema_version = 2
    file           = [IO.Path]::GetFileName($full)
    format         = $fmt
    dimensions     = "$w x $h"
    measured_on    = 'render de 8 bits tal como esta codificado (no datos RAW)'
    icc_profile    = $icc
    exif           = $exif
    warnings       = @($warnings)
    sampling       = [ordered]@{ global_step = $res.Step; sampled_pixels = $res.N; noise_tiles = $res.Tiles; noise_tile_size = $res.TileSize }
    luminance      = [ordered]@{
        mean = [Math]::Round($meanL, 2); std = [Math]::Round($stdL, 2)
        p1 = $p1; p5 = $p5; p50 = $p50; p95 = $p95; p99 = $p99
        tonal_range_p5_p99 = $tonal; exposure_hint = $expHint; contrast_hint = $conHint
    }
    channels       = [ordered]@{
        R_mean = [Math]::Round($res.MeanR, 2); R_std = [Math]::Round($res.StdR, 2)
        G_mean = [Math]::Round($res.MeanG, 2); G_std = [Math]::Round($res.StdG, 2)
        B_mean = [Math]::Round($res.MeanB, 2); B_std = [Math]::Round($res.StdB, 2)
    }
    clipping       = [ordered]@{
        clipped_all_channels_pct = $clipAll
        channel_at_255           = $chAt
        blown_pixels_pct         = $blown
        near_blowout_pct         = $nearBlow
        crushed_black_pct        = $crushed
        near_black_pct           = $nearBlack
        black_all_channels_pct   = (Get-Pct $res.BlackAll)
        note                     = 'clipped_all_channels = R, G y B >= 254: sin dato en un renderizado (en un RAW exportado puede ser solo el render). blown/near_blowout = luma >= 250/240; crushed/near_black = luma <= 5/15.'
    }
    white_balance  = [ordered]@{
        reference           = $refMethod
        reference_pixels    = $res.RefN
        reference_mean_luma = [Math]::Round($res.RefL, 1)
        R_G_ratio           = [Math]::Round($ref[0], 3)
        B_G_ratio           = [Math]::Round($ref[1], 3)
        cast_strength       = [Math]::Round($cast, 3)
        cast_severity       = $sev
        green_deviation     = [Math]::Round($ref[2], 3)
        gray_world_R_G      = [Math]::Round($gw[0], 3)
        gray_world_B_G      = [Math]::Round($gw[1], 3)
        methods_agree       = $agree
        temperature_hint    = $tempHint
        tint_hint           = $tintHint
        confidence          = $conf
        note                = 'cast_strength = R/G - B/G (+ calida, - fria). Con confianza baja la escena puede no tener neutros (bosque, atardecer, focos de color): no corregir a ciegas.'
    }
    noise          = [ordered]@{
        method                = 'Immerkaer 3x3 + mediana |respuesta| / (0.6745*6), teselas a resolucion completa; medios tonos luma 40-210'
        luminance_noise_sigma = (Round-OrNull $res.LumSigma 2)
        chroma_noise_sigma    = (Round-OrNull $res.ChromaSigma 2)
        chroma_to_luma_ratio  = $ratio
        shadow_noise_sigma    = (Round-OrNull $res.ShadowSigma 2)
        level                 = $level
        samples_midtones      = $res.LumSamples
        samples_shadows       = $res.ShadowSamples
        note                  = 'escala 0-255 a 1:1: <2 limpio, 2-5 grano fino, 5-10 visible, >10 fuerte. null = pocos pixeles en la banda (no estimar). La sigma de sombras suele quedarse corta frente a lo que se vera al aclarar.'
    }
    sharpness      = [ordered]@{
        method           = 'media de |dL/dx| y |dL/dy| a resolucion completa (teselas)'
        mean_edge_energy = [Math]::Round($res.EdgeEnergy, 3)
        note             = $sharpNote
    }
    histogram_32bins_pct = $bins.ToArray()
}

if ($Pretty) { Write-Output ($out | ConvertTo-Json -Depth 6) } else { Write-Output ($out | ConvertTo-Json -Depth 6 -Compress) }
