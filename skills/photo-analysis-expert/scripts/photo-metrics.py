#!/usr/bin/env python3
"""
photo-metrics.py - Medicion objetiva de una fotografia renderizada (JSON, esquema v2).

Uso:
    python3 scripts/photo-metrics.py RUTA_IMAGEN [--pretty] [--max-side 2000]

Dependencias: Pillow y NumPy (pip install pillow numpy).
Mismo esquema y algoritmos que photo-metrics.ps1 (Windows sin Python).

Que mide:
  luminance      luma Rec.709 sobre valores codificados (aproximacion perceptual, no luz lineal).
  clipping       % de pixeles con R, G y B >= 254 (sin dato en un renderizado), por canal y por luma.
  white_balance  referencia: 5 % mas brillante de los pixeles SIN canales saturados ("bright
                 pixels", Vaezi Joze et al. 2012), contrastada con gray world; confianza explicita.
  noise          filtro de Immerkaer (1996) con mediana robusta, a resolucion completa en teselas,
                 en medios tonos (luma 40-210) y aparte en sombras (luma 8-40).
  sharpness      energia media de gradiente a resolucion completa (solo comparativa).
  exif           si el archivo lo trae; si no, lo dice. Nunca se infiere.
No lee RAW: exporta antes una copia JPEG o TIFF de 8 bits; las cifras describen ese render.
"""
import argparse
import io
import json
import math
import os
import sys

SCHEMA_VERSION = 2
RAW_EXT = {".cr2", ".cr3", ".crw", ".nef", ".nrw", ".arw", ".srf", ".sr2", ".raf", ".orf",
           ".rw2", ".rwl", ".pef", ".dng", ".srw", ".3fr", ".fff", ".iiq", ".x3f", ".erf",
           ".kdc", ".dcr", ".mrw", ".mos", ".raw"}
HEIF_EXT = {".heic", ".heif", ".avif"}
TILE = 128
MAX_TILES_PER_AXIS = 6
MIN_NOISE_SAMPLES = 2000
SIGMA_K = 0.6745 * 6.0  # mediana de |N(0, (6 s)^2)| = 0.6745 * 6 * s


def emit(obj, pretty=False):
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    print(json.dumps(obj, ensure_ascii=False, indent=2 if pretty else None))


def fail(msg, hint=None):
    out = {"schema_version": SCHEMA_VERSION, "error": msg}
    if hint:
        out["hint"] = hint
    emit(out)
    sys.exit(1)


try:
    import numpy as np
    from PIL import Image
except ImportError as exc:
    fail("Faltan dependencias de Python: %s" % exc,
         "pip install pillow numpy  (en Windows sin Python: photo-metrics.ps1)")


def open_image(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in RAW_EXT:
        fail("Archivo RAW (%s): no se mide directamente." % ext,
             "Exporta una copia JPEG sRGB (calidad 95+) o TIFF de 8 bits y mide esa. Las cifras "
             "describiran ese render, no los datos del sensor: un RAW puede tener margen por "
             "encima del blanco del render.")
    if ext in HEIF_EXT:
        try:
            import pillow_heif
            pillow_heif.register_heif_opener()
        except Exception:
            fail("HEIC/HEIF/AVIF necesita pillow-heif.", "pip install pillow-heif, o exporta a JPEG.")
    try:
        img = Image.open(path)
        img.load()
    except Exception as exc:
        fail("No se pudo abrir la imagen: %s" % exc, "Exporta a JPEG, PNG o TIFF de 8 bits.")
    return img


def read_exif(img):
    try:
        exif = img.getexif()
    except Exception:
        exif = None
    if not exif:
        return {"available": False,
                "reason": "el archivo no contiene EXIF (habitual en PNG, capturas y exportaciones sin metadatos)"}
    try:
        sub = exif.get_ifd(0x8769)
    except Exception:
        sub = {}

    def get(tag):
        return sub.get(tag, exif.get(tag))

    def num(v):
        try:
            if isinstance(v, (tuple, list)):
                if len(v) == 2 and v[1]:
                    return float(v[0]) / float(v[1])
                v = v[0] if v else None
            return None if v is None else float(v)
        except Exception:
            return None

    def text(v):
        if v is None:
            return None
        if isinstance(v, bytes):
            v = v.decode("ascii", "ignore")
        v = str(v).strip("\x00 ").strip()
        return v or None

    iso = num(get(0x8827))
    et, fn, fl = num(get(0x829A)), num(get(0x829D)), num(get(0x920A))
    flash = get(0x9209)
    shutter = None
    if et:
        shutter = ("1/%d" % round(1.0 / et)) if et < 1 else ("%.1f s" % et)
    info = {
        "available": any(v for v in (iso, et, fn, fl)),
        "iso": int(iso) if iso else None,
        "exposure_time": shutter,
        "f_number": round(fn, 1) if fn else None,
        "focal_length_mm": round(fl, 1) if fl else None,
        "flash_fired": bool(int(flash) & 1) if isinstance(flash, int) else None,
        "make": text(get(0x010F)),
        "model": text(get(0x0110)),
        "lens": text(get(0xA434)),
    }
    if not info["available"]:
        info["reason"] = "hay metadatos pero sin datos de exposicion"
    return info


def icc_description(img):
    icc = img.info.get("icc_profile")
    if not icc:
        return None
    try:
        from PIL import ImageCms
        prof = ImageCms.ImageCmsProfile(io.BytesIO(icc))
        return ImageCms.getProfileDescription(prof).strip() or "presente"
    except Exception:
        return "presente"


def to_rgb8(img, warnings):
    mode = img.mode
    if mode.startswith("I;16") or mode in ("I", "F"):
        arr = np.asarray(img, dtype=np.float64)
        top = 65535.0 if arr.max() > 255 else 255.0
        g8 = np.clip(np.rint(arr / top * 255.0), 0, 255).astype(np.uint8)
        warnings.append("imagen de un canal de 16 bits o flotante: reducida a 8 bits para medir")
        return np.stack([g8, g8, g8], axis=-1)
    if mode in ("RGBA", "LA", "PA") or (mode == "P" and "transparency" in img.info):
        try:
            if img.convert("RGBA").getchannel("A").getextrema()[0] < 255:
                warnings.append("hay transparencia: se miden los colores y se ignora el canal alfa")
        except Exception:
            pass
    if mode == "CMYK":
        warnings.append("CMYK convertido a RGB de forma aproximada: ratios de color orientativos")
    if mode in ("L", "1"):
        warnings.append("imagen en escala de grises: las metricas de color no aplican")
    return np.asarray(img.convert("RGB"), dtype=np.uint8)


def luma(r, g, b):
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def percentile(cum, total, p):
    idx = int(np.searchsorted(cum, math.floor(p * total), side="right"))
    return float(min(idx, 255))


def ratios(rgb):
    r, g, b = rgb
    rg = r / g if g > 0 else 1.0
    bg = b / g if g > 0 else 1.0
    gd = (2.0 * g) / (r + b) if (r + b) > 0 else 1.0
    return rg, bg, gd


def direction(x, eps=0.03):
    return 1 if x > eps else (-1 if x < -eps else 0)


def immerkaer(x):
    return (x[:-2, :-2] - 2 * x[:-2, 1:-1] + x[:-2, 2:]
            - 2 * x[1:-1, :-2] + 4 * x[1:-1, 1:-1] - 2 * x[1:-1, 2:]
            + x[2:, :-2] - 2 * x[2:, 1:-1] + x[2:, 2:])


def origins(size, tile, count):
    if count <= 1:
        return [max(0, (size - tile) // 2)]
    return [int(round(k * (size - tile) / float(count - 1))) for k in range(count)]


def robust_sigma(chunks):
    if not chunks:
        return None, 0
    v = np.concatenate(chunks)
    if v.size < MIN_NOISE_SAMPLES:
        return None, int(v.size)
    return float(np.median(v)) / SIGMA_K, int(v.size)


def noise_level(sigma):
    if sigma is None:
        return None
    if sigma < 2:
        return "limpio"
    if sigma < 5:
        return "grano_fino"
    if sigma < 10:
        return "visible"
    return "fuerte"


def r2(x, d=2):
    return None if x is None else round(float(x), d)


def analyze(a, max_side):
    H, W = a.shape[0], a.shape[1]
    step = max(1, int(math.ceil(max(W, H) / float(max_side))))
    s = a[::step, ::step].reshape(-1, 3).astype(np.float64)
    r, g, b = s[:, 0], s[:, 1], s[:, 2]
    L = luma(r, g, b)
    n = int(L.size)
    Lb = np.minimum(np.rint(L), 255).astype(np.int64)
    hist = np.bincount(Lb, minlength=256)[:256]
    cum = np.cumsum(hist)

    def pct(count):
        return round(100.0 * float(count) / n, 2)

    mean_l, std_l = float(L.mean()), float(L.std())
    p1, p5, p50, p95, p99 = [percentile(cum, n, p) for p in (0.01, 0.05, 0.50, 0.95, 0.99)]
    mx, mn = s.max(axis=1), s.min(axis=1)
    clip_all = pct(np.count_nonzero(mn >= 254))
    ch = [pct(np.count_nonzero(s[:, i] >= 254)) for i in range(3)]
    blown, near_blow = pct(hist[250:].sum()), pct(hist[240:].sum())
    crushed, near_black = pct(hist[:6].sum()), pct(hist[:16].sum())
    tonal = p99 - p5

    if mean_l < 55 and p95 < 150:
        exposure_hint = "underexposed"
    elif clip_all > 3 and p5 < 30:
        exposure_hint = "dynamic_range_exceeded"
    elif (blown > 2 or clip_all > 2) and mean_l > 170:
        exposure_hint = "overexposed_clipped"
    elif clip_all > 3:
        exposure_hint = "clipped_highlights"
    elif mean_l < 70:
        exposure_hint = "dark"
    elif mean_l > 200 and near_blow > 15:
        exposure_hint = "bright_washed_out"
    else:
        exposure_hint = "normal_range"
    if tonal < 110 and std_l < 30 and near_black < 2 and near_blow < 2:
        contrast_hint = "low_contrast_flat"
    elif tonal > 190 and std_l > 55:
        contrast_hint = "high_contrast"
    else:
        contrast_hint = "normal"

    # Balance de blancos: 5 % mas brillante de los pixeles sin canales saturados.
    unclipped = mx < 250
    Lu = Lb[unclipped]
    cnt = np.bincount(Lu, minlength=256)[:256]
    sums = [np.bincount(Lu, weights=ch_v[unclipped], minlength=256)[:256] for ch_v in (r, g, b)]
    need = max(1, int(math.ceil(0.05 * int(cnt.sum()))))
    acc, acc_rgb, acc_l = 0, [0.0, 0.0, 0.0], 0.0
    for i in range(255, -1, -1):
        c_i = int(cnt[i])
        if c_i == 0:
            continue
        acc += c_i
        for k in range(3):
            acc_rgb[k] += float(sums[k][i])
        acc_l += float(i * c_i)
        if acc >= need:
            break
    gw = (float(r.mean()), float(g.mean()), float(b.mean()))
    bright = acc >= 200
    if bright:
        ref, ref_l, ref_n = tuple(v / acc for v in acc_rgb), acc_l / acc, acc
        method = "bright_pixels_top5pct_unclipped"
    else:
        ref, ref_l, ref_n = gw, mean_l, n
        method = "gray_world (pocos pixeles claros sin saturar)"
    rg, bg, gd = ratios(ref)
    grg, gbg, _ = ratios(gw)
    cast, gw_cast = rg - bg, grg - gbg
    agree = direction(cast) == direction(gw_cast)
    if bright and ref_n >= 500 and ref_l >= 150 and agree:
        confidence = "high"
    elif bright and ref_l >= 100 and (agree or direction(cast) == 0 or direction(gw_cast) == 0):
        confidence = "medium"
    else:
        confidence = "low"
    temp_hint = "warm_decrease_temperature" if cast > 0.06 else (
        "cool_increase_temperature" if cast < -0.06 else "neutral")
    tint_hint = "green_increase_tint" if gd > 1.08 else ("magenta_decrease_tint" if gd < 0.92 else "neutral")
    ac = abs(cast)
    severity = "neutral" if ac < 0.06 else ("leve" if ac < 0.15 else ("moderada" if ac < 0.35 else "fuerte"))

    # Ruido y nitidez a resolucion completa, en teselas repartidas por la imagen.
    t = min(TILE, H, W)
    lum_v, chr_v, shd_v = [], [], []
    grad_sum, grad_n, tiles = 0.0, 0, 0
    if t >= 16:
        ny = max(1, min(MAX_TILES_PER_AXIS, H // t))
        nx = max(1, min(MAX_TILES_PER_AXIS, W // t))
        for y0 in origins(H, t, ny):
            for x0 in origins(W, t, nx):
                tile = a[y0:y0 + t, x0:x0 + t].astype(np.float64)
                Lt = luma(tile[..., 0], tile[..., 1], tile[..., 2])
                Ct = (tile[..., 2] - tile[..., 0]) / math.sqrt(2.0)
                kl, kc = np.abs(immerkaer(Lt)), np.abs(immerkaer(Ct))
                nb = [Lt[dy:dy + t - 2, dx:dx + t - 2] for dy in range(3) for dx in range(3)]
                nmin, nmax = np.minimum.reduce(nb), np.maximum.reduce(nb)
                cen = Lt[1:-1, 1:-1]
                mid = (cen >= 40) & (cen <= 210) & (nmin >= 20) & (nmax <= 235)
                shd = (cen >= 8) & (cen <= 40) & (nmin >= 2) & (nmax <= 60) & ~mid
                lum_v.append(kl[mid])
                chr_v.append(kc[mid])
                shd_v.append(kl[shd])
                dxg, dyg = np.abs(np.diff(Lt, axis=1)), np.abs(np.diff(Lt, axis=0))
                grad_sum += float(dxg.sum() + dyg.sum())
                grad_n += int(dxg.size + dyg.size)
                tiles += 1
    lum_s, lum_n = robust_sigma(lum_v)
    chr_s, _ = robust_sigma(chr_v)
    shd_s, shd_n = robust_sigma(shd_v)
    edge = grad_sum / grad_n if grad_n else 0.0
    ratio = r2(chr_s / lum_s) if (lum_s and chr_s is not None) else None
    sharp_note = ("ALERTA: ruido alto (sigma %.1f) infla la energia de bordes" % lum_s
                  if lum_s is not None and lum_s > 5 else
                  "solo comparativo entre fotos del mismo sensor y tamano; no sustituye mirar al 100%")

    return {
        "sampling": {"global_step": step, "sampled_pixels": n, "noise_tiles": tiles, "noise_tile_size": t},
        "luminance": {"mean": r2(mean_l), "std": r2(std_l), "p1": p1, "p5": p5, "p50": p50, "p95": p95,
                      "p99": p99, "tonal_range_p5_p99": tonal, "exposure_hint": exposure_hint,
                      "contrast_hint": contrast_hint},
        "channels": {"R_mean": r2(r.mean()), "R_std": r2(r.std()), "G_mean": r2(g.mean()),
                     "G_std": r2(g.std()), "B_mean": r2(b.mean()), "B_std": r2(b.std())},
        "clipping": {
            "clipped_all_channels_pct": clip_all,
            "channel_at_255": "R=%s%% G=%s%% B=%s%%" % (ch[0], ch[1], ch[2]),
            "blown_pixels_pct": blown,
            "near_blowout_pct": near_blow,
            "crushed_black_pct": crushed,
            "near_black_pct": near_black,
            "black_all_channels_pct": pct(np.count_nonzero(mx <= 1)),
            "note": "clipped_all_channels = R, G y B >= 254: sin dato en un renderizado (en un RAW exportado "
                    "puede ser solo el render). blown/near_blowout = luma >= 250/240; crushed/near_black = luma <= 5/15.",
        },
        "white_balance": {
            "reference": method,
            "reference_pixels": int(ref_n),
            "reference_mean_luma": r2(ref_l, 1),
            "R_G_ratio": r2(rg, 3), "B_G_ratio": r2(bg, 3),
            "cast_strength": r2(cast, 3), "cast_severity": severity,
            "green_deviation": r2(gd, 3),
            "gray_world_R_G": r2(grg, 3), "gray_world_B_G": r2(gbg, 3),
            "methods_agree": bool(agree),
            "temperature_hint": temp_hint, "tint_hint": tint_hint,
            "confidence": confidence,
            "note": "cast_strength = R/G - B/G (+ calida, - fria). Con confianza baja la escena puede no tener "
                    "neutros (bosque, atardecer, focos de color): no corregir a ciegas.",
        },
        "noise": {
            "method": "Immerkaer 3x3 + mediana |respuesta| / (0.6745*6), teselas a resolucion completa; medios tonos luma 40-210",
            "luminance_noise_sigma": r2(lum_s),
            "chroma_noise_sigma": r2(chr_s),
            "chroma_to_luma_ratio": ratio,
            "shadow_noise_sigma": r2(shd_s),
            "level": noise_level(lum_s),
            "samples_midtones": lum_n, "samples_shadows": shd_n,
            "note": "escala 0-255 a 1:1: <2 limpio, 2-5 grano fino, 5-10 visible, >10 fuerte. null = pocos pixeles "
                    "en la banda (no estimar). La sigma de sombras suele quedarse corta frente a lo que se vera al aclarar.",
        },
        "sharpness": {"method": "media de |dL/dx| y |dL/dy| a resolucion completa (teselas)",
                      "mean_edge_energy": r2(edge, 3), "note": sharp_note},
        "histogram_32bins_pct": [round(100.0 * float(x) / n, 3) for x in hist.reshape(32, 8).sum(axis=1)],
    }


def main():
    ap = argparse.ArgumentParser(description="Medicion objetiva de una fotografia (JSON, esquema v2)")
    ap.add_argument("path")
    ap.add_argument("--pretty", action="store_true")
    ap.add_argument("--max-side", type=int, default=2000,
                    help="lado maximo de la muestra global; el ruido se mide siempre a resolucion completa")
    args = ap.parse_args()
    if not os.path.isfile(args.path):
        fail("Archivo no encontrado: %s" % args.path)
    img = open_image(args.path)
    warnings = []
    exif = read_exif(img)
    icc = icc_description(img)
    fmt = img.format
    a = to_rgb8(img, warnings)
    out = {
        "schema_version": SCHEMA_VERSION,
        "file": os.path.basename(args.path),
        "format": fmt,
        "dimensions": "%d x %d" % (a.shape[1], a.shape[0]),
        "measured_on": "render de 8 bits tal como esta codificado (no datos RAW)",
        "icc_profile": icc,
        "exif": exif,
        "warnings": warnings,
    }
    out.update(analyze(a, max(64, args.max_side)))
    emit(out, args.pretty)


if __name__ == "__main__":
    main()
