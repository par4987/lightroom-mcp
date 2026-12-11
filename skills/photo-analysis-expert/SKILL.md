---
name: photo-analysis-expert
description: Diagnostica fotografías con medición objetiva de píxeles y las revela o edita en Lightroom Classic con valores exactos de slider. Úsala siempre que el usuario comparta una foto concreta (archivo, ruta o foto del catálogo) y quiera saber qué le pasa o cómo mejorarla, aunque no nombre Lightroom ni pida un análisis — foto oscura o quemada, cielo blanco, grano o ruido por ISO alto, dominante naranja o azul, balance de blancos, contraste plano o foto sosa, desenfoque, horizonte torcido, recorte, revelar un RAW, pasar a blanco y negro o sincronizar ajustes a un lote; también si escribe en inglés (fix my photo, why is it so orange). Cubre además la limpieza de manchas de polvo del sensor o la lente y cuánto se pueden levantar las sombras antes de que el ruido arruine la foto. Cubre retrato, paisaje, calle, arquitectura, producto, noche y B&N. No la uses para elegir o comparar equipo, teoría sin una imagen, restaurar copias impresas antiguas, generar imágenes ni montajes con capas en Photoshop.
---

# photo-analysis-expert

Diagnóstico técnico de fotografías y revelado en Lightroom Classic. La unidad de trabajo es una imagen concreta (archivo, ruta o foto del catálogo). El entregable es un diagnóstico con la evidencia etiquetada y un plan de edición con claves y valores de slider que el usuario puede aplicar a mano aunque Lightroom no esté conectado.

Responde en el idioma del usuario. Nombra los sliders como en Lightroom en inglés y da su clave cuando vayas a aplicarlos (Exposure / `Exposure2012`). Si el usuario edita en otro programa, traduce el plan a conceptos equivalentes y dilo.

## `mode` es una compuerta dura, no una descripción de intención

Por defecto estás en **`propose`**: describes el cambio y esperás a que la persona diga que sí. Llamá a una herramienta que modifica el catálogo solo ante un pedido explícito en el mensaje del usuario, o después de una propuesta que ya hiciste y aprobó. Leer, previsualizar y proponer siempre está permitido.

Sin un `auto` explícito en el mensaje del usuario (o un sí a tu propuesta), NO llames herramientas que escriben: `set_develop_settings`, `set_white_balance`, `apply_auto`, `set_rating`, `set_flags`, `set_color_label`, `set_keywords`, `batch_metadata`, `add_*`, `remove_*`, `set_mask_*`, `delete_*`, `create_*`, `apply_develop_preset`, `copy_develop_settings`, `ai_denoise`, `rotate_photo`, `organize_collection`, `match_photo_style`. Si después dice que sí, pasás a `auto` solo para esa edición.

## Por qué la evidencia va etiquetada

El usuario decide con tu diagnóstico si una foto se salva, se repite o se tira. Un dato inventado (un porcentaje de clipping, un ISO "leído" que en realidad dijo el usuario) es peor que ninguno, porque parece medido. Cada afirmación lleva su origen:

| Etiqueta | Qué es | Ejemplo |
|---|---|---|
| Medición | salida de `photo-metrics`, de los scripts de polvo/ruido o valor devuelto por Lightroom | `clipped_all_channels_pct = 18.4` |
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

Para polvo y margen de sombras hay scripts aparte (ver más abajo) que necesitan **píxeles a resolución completa**: un export, nunca `get_photo_preview`.

**3. ¿Qué pasa con Lightroom?** `list_folders` es la prueba de vida. Informa exactamente lo que encontraste:
- error "plugin not connected" → no conectado; explica la solución (Lightroom Classic → File/Archivo → Plug-in Manager → plugin del MCP → Start Server) y entrega igualmente el plan completo;
- responde → conectado, sin coletillas sobre su estabilidad;
- conectado pero `search_photos` devuelve 0 → la foto no está en el catálogo (ofrece `import_photos`);
- no hay herramientas de Lightroom en la sesión → "desde aquí no tengo acceso a Lightroom", que no es lo mismo que "desconectado".
No inventes causas de un fallo: describe el síntoma.

## Polvo y ruido medidos

Dos cosas que un agente no puede medir mirando un preview: **dónde está el polvo** y **cuánto se pueden subir las sombras**. Necesitan píxeles completos; hechas a ojo sobre un JPEG reducido están mal.

### Polvo — dos etapas, la segunda no es opcional

**Etapa 1, candidatos por foto:**

```bash
python scripts/detect_dust.py exported.jpg --crop 0.078,0.922,0,1
```

Devuelve manchas oscuras, redondas y suaves en zonas claras y lisas. No distingue polvo de una piedra oscura sobre arena clara: tratalo como candidatos, nunca como "el polvo de esta foto".

**Etapa 2, veredicto entre fotos:** `python scripts/correlate_dust.py manifest.json`, donde el manifest lista cada foto con su `scene`, su `lens` y su crop:

```json
[{"image": "/tmp/dust/DSC02993.jpg", "scene": "cascada",
  "lens": "E PZ 16-50mm F3.5-5.6 OSS", "crop": [0.078, 0.922, 0.0, 1.0]}]
```

La suciedad cae en la misma coordenada del sensor en todas las fotos; lo de la escena no. Un candidato es `persistent` solo si reaparece en al menos dos **escenas distintas**. Las etiquetas de escena cargan todo el argumento: dos fotos son la misma escena si la cámara apuntaba a lo mismo, sin importar el reloj. Cada entrada persistente trae `background_similarity` (cerca de 0 es lo esperable; > 0.5 trae un `warning` que se pondera, no se ignora) y `orientation_error` si mezclás retrato y paisaje (hay que correrlas por separado).

No compares coordenadas entre lentes distintas: Lightroom aplica el perfil de distorsión de cada lente antes de exportar y la mancha se corre hasta 0.024 del ancho. Y no afirmes que el polvo es del sensor y no de la lente: ambos quedan fijos en coordenadas del sensor sin neutralizar el perfil. `persistent` es la palabra honesta.

La limpieza de polvo (Distraction Removal) es solo UI, no hay llamada del SDK: da las coordenadas y que la persona la corra; después re-exportá y repetí la etapa 1 para verificar.

### Ruido y margen de sombras

```bash
python scripts/estimate_noise.py exported.jpg
```

Da ruido por banda y `headroom_stops` (cuánto se puede subir la sombra antes de que el grano moleste). Acota con eso `Exposure` y `Shadows` antes de proponerlos, y cuando el margen se agota subí `set_noise_reduction` de luminancia **junto con** la subida, no después. Si `headroom_stops` es `null`, la foto no tiene una zona de sombra plana donde medir: decilo; no lo estimes desde el ISO. Mide el render (tras demosaico y reducción por defecto), no el sensor.

## Flujo

### 1. Inspeccionar
- En Lightroom: `search_photos` → `get_photo_metadata` (ISO, apertura, velocidad, focal, flash) → `get_develop_settings fields='all'` (lo ya aplicado; no repitas ajustes) → `list_masks` → `get_photo_preview`.
- Archivo suelto: `photo-metrics` y mirar la imagen.
- Mira siempre la imagen además de medir: la dirección de la luz, el motivo, la intención y la composición no salen en los números.

### 2. Diagnosticar
Clasifica el problema principal y los secundarios: `underexposed`, `overexposed_clipped`, `dynamic_range_exceeded`, `dark_low_key`, `bright_high_key`, `flat_low_contrast`, `color_cast`, `high_iso_noise`, `soft_focus`, `composition_fix`.

Para cada uno: evidencia → inferencia → severidad → acción (o "no recuperable" y una alternativa).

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
| `references/08-polvo-atribucion.md` | polvo: qué se midió, `FilterList` y la trampa del perfil de lente (en inglés, material medido) |
| `references/09-recetas-de-escena.md` | receta por escena con presupuesto de ruido (en inglés) |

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

## Herramientas del MCP (93 en total)

El catálogo completo, con claves de slider y reglas de aplicación, está en `06-lightroom-operaciones.md`. Estas son las familias y cuándo mirarlas:

- **Diagnóstico y evidencia (solo lectura):** `get_photo_preview` y `get_photo_previews` (varias fotos de una vez, cada una con su `image_index`), `get_photo_stats` (histograma, clipping y nitidez del render medidos en el servidor), `rank_by_sharpness` (ordena una ráfaga; la nitidez solo se compara dentro de una escena), `find_duplicate_groups`, `summarize_develop_settings` (tu propio estilo por cámara e ISO), `photo-metrics` para archivos sueltos.
- **Revelado global:** `get_develop_settings` / `set_develop_settings` (una foto o `items` en lote), `set_white_balance`, `set_tone_curve` / `get_tone_curve`, `apply_auto`, `apply_develop_preset`, `copy_develop_settings`, `reset_develop` (también en lote con `photo_ids`).
- **Máscaras:** `add_ai_mask`, `add_range_mask`, `add_local_adjustment` (`linear`, `radial` o `brush` con `dabs`), `list_masks`, `set_mask_adjustments`, `remove_mask`, `delete_masks`, `invert_mask`, `combine_mask`, `add_brush_strokes`, `update_gradient_mask`, `create_mask_batch`, `set_mask_curves`, `edit_mask_point_colors`, `toggle_mask_overlay`.
- **Spots:** `get_spots` (spots clásicos y áreas modernas como Generative Remove), `add_spots`, `update_spot`, `delete_spot`, `clear_spots`.
- **Organización:** colecciones normales e inteligentes (`list/create/add/remove/delete`, `get_smart_collection`, `update_smart_collection`, `organize_collection`), keywords (`set_keywords`, `list_keywords`, `rename_keyword`, `remove_keyword_subtree`, `auto_keyword`), metadatos (`batch_metadata`, `set_gps`, `set_location`, `get_photo_metadata`), `set_rating`, `set_flags`, `set_color_label`, `get_photo_status`.
- **Instantáneas y undo:** `create_snapshot` (con `replace`), `list_develop_snapshots`, `apply_develop_snapshot`, `delete_develop_snapshot`, `undo_last_step` (deshace el historial COMPARTIDO: exige `confirm`).
- **Import/export:** `import_photos`, `export_photos` (acepta `preset_name` de tus presets guardados), `list_export_presets`, `export_photo_metadata` (metadatos de hasta 1000 fotos a un JSON).

Dos switches del servidor que cambian lo que ves: `LIGHTROOM_MCP_READ_ONLY` (oculta y rechaza todo lo que escribe) y `LIGHTROOM_MCP_TOOLSETS` (`core`, `develop`, `masks` o `all`). Las herramientas destructivas piden confirmación humana; si el cliente no puede mostrarla, se rechazan salvo opt-in explícito.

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

## Límites honestos

- Los scripts de polvo y ruido necesitan un **export a resolución completa**, no `get_photo_preview`.
- El polvo solo se ve en zonas lisas y claras. Una foto sin cielo ni altas luces planas no devuelve nada, y eso no prueba que no haya polvo.
- Una sola foto nunca decide si una mancha es polvo: si solo tenés una, decí lo que encontraste y que no se puede confirmar.
- Lo que mide el servidor (`get_photo_stats`) es el JPEG renderizado, no el sensor: clipping y foco son aproximados por construcción.

## Referencias

- `references/` 01–07: exposición, luz, color, ruido, composición, operaciones y recetas por género.
- `references/08-polvo-atribucion.md` y `09-recetas-de-escena.md`: material medido del advisor original (en inglés) sobre polvo y recetas por escena.
- `evals/`: casos de referencia con respuestas medidas (`cases.json`), rúbrica (`rubric.md`), evals de la skill (`evals.json`) y de disparo (`trigger-evals.json`).
- `scripts/`: `photo-metrics` (py y ps1), `detect_dust`, `correlate_dust`, `estimate_noise`, `run_evals`.
