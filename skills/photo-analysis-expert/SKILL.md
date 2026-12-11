---
name: photo-analysis-expert
description: Diagnostica fotografías con medición objetiva de píxeles y las revela o edita en Lightroom Classic con valores exactos de slider. Úsala siempre que el usuario comparta una foto concreta (archivo, ruta o foto del catálogo) y quiera saber qué le pasa o cómo mejorarla, aunque no nombre Lightroom ni pida un análisis — foto oscura o quemada, cielo blanco, grano o ruido por ISO alto, dominante naranja o azul, balance de blancos, contraste plano o foto sosa, desenfoque, horizonte torcido, recorte, revelar un RAW, pasar a blanco y negro o sincronizar ajustes a un lote; también si escribe en inglés (fix my photo, why is it so orange). Cubre retrato, paisaje, calle, arquitectura, producto, noche y B&N. No la uses para elegir o comparar equipo, teoría sin una imagen, restaurar copias impresas antiguas, generar imágenes ni montajes con capas en Photoshop.
---

# photo-analysis-expert

Diagnóstico técnico de fotografías y revelado en Lightroom Classic. La unidad de trabajo es una imagen concreta (archivo, ruta o foto del catálogo). El entregable es un diagnóstico con la evidencia etiquetada y un plan de edición con claves y valores de slider que el usuario puede aplicar a mano aunque Lightroom no esté conectado.

Responde en el idioma del usuario. Nombra los sliders como en Lightroom en inglés y da su clave cuando vayas a aplicarlos (Exposure / `Exposure2012`). Si el usuario edita en otro programa, traduce el plan a conceptos equivalentes y dilo.

## Por qué la evidencia va etiquetada

El usuario decide con tu diagnóstico si una foto se salva, se repite o se tira. Un dato inventado (un porcentaje de clipping, un ISO "leído" que en realidad dijo el usuario) es peor que ninguno, porque parece medido. Cada afirmación lleva su origen:

| Etiqueta | Qué es | Ejemplo |
|---|---|---|
| Medición | salida de `photo-metrics` o valor devuelto por Lightroom | `clipped_all_channels_pct = 18.4` |
| Dato del archivo | EXIF o ajustes leídos con una herramienta | ISO 6400 según `get_photo_metadata` |
| Dato del usuario | lo que dijo el usuario, sin verificar | "ISO 6400, según indicas" |
| Inspección visual | lo que ves; sin cifras de píxel | "el cielo es blanco uniforme en aproximadamente el tercio superior" |
| Inferencia | tu lectura profesional de lo anterior | "al subir sombras aparecerá más ruido" |

Si no pudiste medir, dilo una vez al principio y di por qué (por ejemplo, "no hay Python ni PowerShell en este entorno"). Desde ahí no escribas histogramas numéricos, porcentajes de clipping, ratios de canal ni sigmas: describe. Una fracción aproximada del encuadre ("casi un tercio") es aceptable como inspección visual si se presenta como aproximación.

## Tres hechos que fijas antes de diagnosticar

**1. Tipo de archivo.** Cambia las escalas y lo que es recuperable.

| | RAW (CR3, NEF, ARW, RAF, DNG de cámara…) | Renderizado (JPEG, PNG, TIFF, HEIC) |
|---|---|---|
| `Temperature` / `Tint` | Kelvin 2000–50000 / −150…+150 | relativos −100…+100 / −100…+100 |
| Presets de WB | Daylight, Cloudy, Shade, Tungsten, Fluorescent, Flash | solo As Shot, Auto, Custom |
| Blanco quemado en pantalla | puede tener margen en el sensor | 255 en R, G y B = pérdida definitiva |
| Denoise con IA | sí | no: reducción de ruido manual |

**2. ¿Puedes medir?** Desde la carpeta de la skill: `python3 scripts/photo-metrics.py <imagen> --pretty` (Pillow + NumPy; Linux, macOS, Windows). En Windows sin Python, `scripts/photo-metrics.ps1 -Path <imagen> -Pretty` da el mismo JSON. Ninguno lee RAW: para un RAW del catálogo exporta una copia JPEG sRGB temporal (`export_photos`, calidad 95+) y mide esa, recordando que describe el render actual y no el sensor. El JSON incluye el EXIF si el archivo lo trae y dice explícitamente cuando no (habitual en PNG): no lo completes con suposiciones.

**3. ¿Qué pasa con Lightroom?** `list_folders` es la prueba de vida. Informa exactamente lo que encontraste:
- error "plugin not connected" → no conectado; explica la solución (Lightroom Classic → File/Archivo → Plug-in Manager → plugin del MCP → Start Server) y entrega igualmente el plan completo;
- responde → conectado, sin coletillas sobre su estabilidad;
- conectado pero `search_photos` devuelve 0 → la foto no está en el catálogo (ofrece `import_photos`);
- no hay herramientas de Lightroom en la sesión → "desde aquí no tengo acceso a Lightroom", que no es lo mismo que "desconectado".
No inventes causas de un fallo: describe el síntoma.

## Flujo

### 1. Inspeccionar
- En Lightroom: `search_photos` → `get_photo_metadata` (ISO, apertura, velocidad, focal, flash) → `get_develop_settings fields='all'` (lo ya aplicado; no repitas ajustes) → `list_masks` → `get_photo_preview`.
- Archivo suelto: `photo-metrics` y mirar la imagen.
- Mira siempre la imagen además de medir: la dirección de la luz, el motivo, la intención y la composición no salen en los números.

### 2. Diagnosticar
Clasifica el problema principal y los secundarios: `underexposed`, `overexposed_clipped`, `dynamic_range_exceeded`, `dark_low_key`, `bright_high_key`, `flat_low_contrast`, `color_cast`, `high_iso_noise`, `soft_focus`, `composition_fix`. Para cada uno: evidencia → inferencia → severidad → acción (o "no recuperable" y una alternativa).

Distingue error de intención antes de corregir: una hora dorada cálida, un retrato low-key o una silueta a contraluz son la foto. Si es ambiguo y la corrección cambia mucho el resultado, pregunta o da las dos variantes.

Carga solo las referencias que el caso necesite:

| Referencia | Cuándo |
|---|---|
| `references/01-exposicion-y-tono.md` | exposición, clipping, sombras, histograma, curva (casi siempre) |
| `references/02-iluminacion.md` | dirección y calidad de la luz, contraluz, flash, máscaras por zonas de luz |
| `references/03-color-y-balance-de-blancos.md` | dominantes, WB, piel, HSL, grading, blanco y negro |
| `references/04-ruido-y-enfoque.md` | ISO alto, grano, Denoise, nitidez, desenfoque |
| `references/05-composicion.md` | recorte, horizonte, perspectiva, peso visual |
| `references/06-lightroom-operaciones.md` | antes de escribir claves de slider o usar herramientas MCP |
| `references/07-recetas-por-genero.md` | género claro y quieres puntos de partida |

### 3. Planificar y aplicar
Lightroom es no destructivo y renderiza siempre en un orden interno fijo: el orden en que se mueven los sliders no cambia el resultado. El orden del plan es un orden de juicio, primero lo que condiciona cómo valoras lo demás:

1. Lo que cambia la base: Denoise con IA (solo RAW; Adobe recomienda aplicarlo antes que máscaras IA y Remove), perfil, corrección de lente.
2. Balance de blancos: una dominante falsea tu lectura de exposición y de color.
3. Exposición y tono: `Exposure2012` → `Whites2012`/`Blacks2012` → `Highlights2012`/`Shadows2012`.
4. Reducción de ruido, decidida junto con la subida de sombras: lo que levantes en ISO alto revelará ruido.
5. Presencia y curva: `Texture`, `Clarity2012`, `Dehaze`, `Vibrance`, curva.
6. HSL, grading o blanco y negro.
7. Nitidez, juzgada al 100 % con la reducción de ruido ya decidida.
8. Máscaras locales → 9. recorte y transformación → 10. efectos (viñeta, grano).

Al aplicar con herramientas: `create_snapshot` antes de lo arriesgado (Denoise, recorte fuerte, reset, lote); aplica por bloques y mira `get_photo_preview` entre bloques; en lotes, aplica a una foto, revisa el preview y solo después propaga con `copy_develop_settings` y una lista explícita de ajustes (sin recorte ni máscaras salvo que se pida). Tras cada bloque, di qué cambió y qué confirmaste en el preview. Nunca digas que aplicaste algo que ninguna herramienta confirmó.

### 4. Verificar
Preview tras cada bloque. Si exportaste un JPEG, vuelve a medir (por ejemplo, que el clipping no creció). Si no convence, vuelve al diagnóstico con la nueva evidencia en vez de apilar ajustes.

## Qué es recuperable
- Renderizado con R, G y B a 255: no hay dato. Bajar Exposure o Highlights solo da un gris plano. Alternativas reales: máscara de cielo para dar tono o degradado (maquillaje, no recuperación), sustituir el cielo fuera de Lightroom, o en la próxima toma HDR/bracketing, filtro degradado ND o exponer para el cielo.
- Un solo canal a 255 con los otros bajos: color saturado, no blanco quemado → HSL o Whites.
- RAW que se ve quemado: puede tener margen. Pruébalo (`Exposure2012` −1, `Highlights2012` −100) y mira si aparece textura; Lightroom reconstruye si al menos un canal no saturó en el sensor. Si no aparece nada, es pérdida.
- Sombras: casi siempre recuperables, a costa de ruido; más caro cuanto más ISO y más subexposición.

## Umbrales de referencia
Heurísticos y los mismos que usa el script (escala 0–255):

| Campo | Lectura |
|---|---|
| `luminance.mean` | < 55 muy oscura · 55–90 oscura · 90–170 normal · > 190 clave alta. Confirma con p5/p95: la media engaña con cielos |
| `luminance.exposure_hint` | `underexposed` · `dynamic_range_exceeded` · `overexposed_clipped` · `clipped_highlights` · `dark` · `bright_washed_out` · `normal_range` |
| `clipping.clipped_all_channels_pct` (R, G, B ≥ 254) | > 1 % pérdida visible · > 5 % severa |
| `clipping.channel_at_255` | un canal alto y los demás ~0 = saturación de color |
| `clipping.crushed_black_pct` (luma ≤ 5) | > 10 % sombras sin detalle (en low-key puede ser intencional) |
| `luminance.contrast_hint` | `low_contrast_flat` si el rango p5–p99 < 110 y std < 30 sin extremos |
| `white_balance.cast_strength` (R/G − B/G) | abs < 0.06 neutra · 0.06–0.15 leve · 0.15–0.35 moderada · > 0.35 fuerte (+ cálida, − fría) |
| `white_balance.confidence` | `low` → no corrijas a ciegas: describe y busca un neutro |
| `noise.luminance_noise_sigma` | < 2 limpio · 2–5 grano fino · 5–10 visible · > 10 fuerte; `null` = no medible, no lo estimes |
| `sharpness.mean_edge_energy` | solo comparativa entre fotos del mismo sensor y tamaño |

## Formato de respuesta

Usa esta estructura y omite lo que no aplique en vez de rellenarlo.

```
## Diagnóstico — <archivo>

**Evidencia**: medición con photo-metrics / inspección visual (motivo) · **Archivo**: RAW / renderizado (formato)
**Captura**: ISO … · f/… · 1/… s · … mm — fuente: EXIF / según el usuario / no disponible
**Ajustes previos**: … / sin edición previa / no consultable

### 1. Exposición y tono
- Evidencia: …
- Inferencia: …
- Severidad: leve / moderada / severa
- Acción: Exposure2012 = +0.9 · Shadows2012 = +25 · …

### 2. Color y balance de blancos
### 3. Ruido y nitidez
### 4. Composición (si procede)

## Plan de edición (orden de juicio)
1. …

## Límites y alternativas (si algo no es recuperable)

## Estado de Lightroom
Lo observado: conectado / no conectado (error literal) / conectado pero foto no encontrada / sin herramientas de Lightroom en esta sesión.
```

Los valores son puntos de partida: dilo, y di qué mirar en el preview para afinarlos.
