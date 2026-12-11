# Changelog — photo-analysis-expert

## v2 · septiembre 2026

Revisión con skill-creator: cada afirmación técnica contrastada con documentación de Adobe, el SDK de Lightroom Classic y literatura de procesado de imagen; coherencia interna; script de métricas multiplataforma; evals ampliadas.

### Errores de hecho corregidos
- Escala de temperatura: Kelvin (2000–50000) y Tint ±150 solo existen en RAW. En JPEG/PNG/TIFF, Temp y Tint son relativos −100…+100 y los presets se reducen a As Shot/Auto/Custom. La v1 proponía Kelvin para cualquier archivo, y las cuatro fixtures son PNG.
- Denoise con IA: desde Lightroom Classic 14.4 está en el panel Detalle, es no destructivo y no crea DNG; solo funciona con RAW (no JPEG/PNG/TIFF/PSD). Adobe recomienda aplicarlo antes que máscaras IA y Remove. La v1 decía "12.4+, escribe un DNG" y lo sugería para cualquier ISO ≥ 3200.
- Orden de operaciones: Lightroom renderiza en un orden interno fijo; mover sliders en otro orden no cambia el resultado. El orden del plan pasa a ser un orden de juicio. Desaparece "afilar antes de reducir ruido amplifica el grano" y la contradicción entre el principio 6 y la eval 1.
- Blanco y negro: la mezcla se hace con GrayMixer*, no con LuminanceAdjustment*.
- Contrast: en positivo separa los medios tonos y comprime los extremos (la v1 decía que los comprime).
- Altas luces en RAW: un RAW que se ve quemado puede tener margen; la pérdida definitiva de "255 en los tres canales" es de archivos renderizados.
- Tabla de Kelvin: separa la temperatura de la fuente del valor que se pone; bombilla doméstica ≈ 2700 K.
- Producto: si el destino exige fondo 255, el fondo debe llegar a 255 y el producto no (la v1 prohibía tocar 255).
- Horizonte: "0.3° se nota tanto como 3°" sustituido por una tolerancia realista.

### Coherencia
- Una sola tabla de umbrales (SKILL.md), la misma que usa el script. La v1 tenía tres calibraciones de ruido distintas y el script usaba n ≥ 50 donde el SKILL exigía 500.
- Unidades de WB unificadas en 02, 03 y 07; claves y rangos del SDK revisados en 06 (Color Grading, ruido, Transform, CropAngle frente a straightenAngle).

### Script de métricas (esquema v2)
- Nuevo photo-metrics.py (Python 3 + Pillow + NumPy): Linux, macOS, Windows y sandboxes de Claude. El .ps1 dependía de System.Drawing, que desde .NET 6 solo funciona en Windows.
- photo-metrics.ps1 reescrito con núcleo C#: mismo JSON y mucho más rápido que el bucle en PowerShell.
- Clipping real (clipped_all_channels_pct: R, G y B ≥ 254) además de luma ≥ 250.
- Dominante por "bright pixels" sin saturar contrastada con gray world, con confidence explícita. La v1 incluía píxeles saturados, que empujan la medida hacia neutro.
- Ruido: filtro de Immerkær con mediana, a resolución completa en teselas (la v1 usaba primeras diferencias sobre píxeles submuestreados, sensibles a gradientes); sigma de sombras aparte.
- EXIF leído o marcado como no disponible (evita EXIF inventado en PNG).
- Nuevas pistas dynamic_range_exceeded y clipped_highlights, que la media ocultaba.
- RAW y HEIC se rechazan con instrucciones en vez de un error de GDI+.

### Skill
- Descripción con disparadores reales (sin nombrar Lightroom, en inglés) y exclusiones precisas.
- Cinco etiquetas de evidencia, incluida "dato del usuario" (el ISO que dice el usuario no es EXIF leído).
- Cuatro estados de Lightroom, incluido "sin herramientas de Lightroom en esta sesión".
- Error frente a intención; menos mayúsculas y más porqués.

### Evals
- Actualizadas las 4 existentes (escala relativa en PNG, Denoise no aplicable a PNG, orden de juicio).
- 4 nuevas: Kelvin en JPEG, cielo quemado con RAW disponible, B&N con GrayMixer, lote en catálogo con preview gate.
- evals/trigger-evals.json: 20 consultas para optimizar la descripción (10 deben activar; 10 casi-aciertos que no).

### Pendiente
1. Ejecutar las 8 evals con las fixtures (copia tu carpeta fixtures/ junto a la skill; no van en este paquete).
2. Optimizar la descripción con scripts.run_loop de skill-creator en Claude Code usando trigger-evals.json.
3. Confirmar con get_develop_settings que tu MCP usa estas claves y que ai_denoise corresponde a tu versión de Lightroom Classic.

### Fuentes
- Adobe · Enhance y Denoise en Lightroom Classic: https://helpx.adobe.com/lightroom-classic/help/enhance-details.html
- Julieanne Kost (Adobe) · WB en RAW frente a JPEG: https://jkost.com/blog/2024/08/changing-white-balance-vibrance-and-saturation-in-lightroom-classic.html
- Mastering Lightroom · Denoise no destructivo desde 14.4: https://mastering-lightroom.com/denoise-lightroom-classic/
- SDK de Lightroom Classic · LrDevelopController: https://lrc.mcor.dev/modules/LrDevelopController.html
- Adobe Community · orden interno de procesado: https://community.adobe.com/t5/lightroom-classic-discussions/internal-order-of-adjustments-for-raw-development/td-p/14006382
- Jim Kasson · margen de altas luces en RAW: https://blog.kasson.com/z9/lightroom-highlight-recovery
- Microsoft · System.Drawing.Common solo en Windows: https://learn.microsoft.com/dotnet/core/compatibility/core-libraries/6.0/system-drawing-common-windows-only
- Adobe · notas de versión de Lightroom Classic 15.5: https://helpx.adobe.com/lightroom-classic/help/whats-new/release-notes.html
- Immerkær, J. (1996). Fast Noise Variance Estimation. CVIU 64(2):300–302.
- Vaezi Joze, Drew, Finlayson, Troncoso Rey (2012). The Role of Bright Pixels in Illumination Estimation. IS&T CIC 20:41–46.
