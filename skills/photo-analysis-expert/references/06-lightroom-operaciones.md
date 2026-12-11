# 06 — Operaciones en Lightroom Classic (herramientas MCP)

Léela antes de escribir claves de slider o llamar herramientas. Si el esquema de una herramienta de tu MCP difiere de lo que se describe aquí, manda el esquema de la herramienta.

## Estado de conexión
`list_folders` es la prueba de vida.
- Error "Lightroom plugin not connected…": explica la solución sin tecnicismos (Lightroom Classic → File/Archivo → Plug-in Manager → plugin del MCP → Start Server) y entrega el plan completo con valores; al reconectar, empieza de nuevo por `list_folders`.
- Sin herramientas de Lightroom en la sesión: dilo tal cual ("en esta sesión no tengo acceso a Lightroom"); no es lo mismo que "desconectado".
- Conectado pero `search_photos` devuelve 0: la foto no está en el catálogo (ofrece `import_photos`).

## Claves
Las claves con sufijo 2012 (`Exposure2012`, `Contrast2012`…) son las de los ajustes de revelado de la foto (las que devuelve `get_develop_settings` y las del XMP). El `LrDevelopController` del SDK usa nombres cortos (`Exposure`, `Contrast`, `Highlights`…) y `straightenAngle` para el ángulo. Usa las que devuelva `get_develop_settings` en tu instalación.

| Slider | Clave | Rango |
|---|---|---|
| Exposición | `Exposure2012` | −5…+5 EV |
| Contraste, altas luces, sombras, blancos, negros | `Contrast2012`, `Highlights2012`, `Shadows2012`, `Whites2012`, `Blacks2012` | −100…+100 |
| Textura, claridad, desempañar | `Texture`, `Clarity2012`, `Dehaze` | −100…+100 |
| Vibrancia, saturación | `Vibrance`, `Saturation` | −100…+100 |
| Temperatura | `Temperature` | RAW: 2000–50000 K · renderizado: −100…+100 |
| Tinte | `Tint` | RAW: −150…+150 · renderizado: −100…+100 (negativo = verde) |
| Curva | `ToneCurvePV2012`, `ToneCurvePV2012Red/Green/Blue` | pares 0–255 |
| HSL | `HueAdjustment*`, `SaturationAdjustment*`, `LuminanceAdjustment*` (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta) | −100…+100 |
| Mezcla B&N | `GrayMixer*` (mismos 8 canales) | −100…+100 |
| B&N | `ConvertToGrayscale` | true/false |
| Color Grading | `SplitToningShadowHue/Saturation`, `SplitToningHighlightHue/Saturation`, `ColorGradeMidtoneHue/Sat`, `ColorGradeShadowLum`, `ColorGradeMidtoneLum`, `ColorGradeHighlightLum`, `ColorGradeGlobalHue/Sat/Lum`, `SplitToningBalance`, `ColorGradeBlending` | hue 0–360 · sat 0–100 |
| Nitidez | `Sharpness`, `SharpenRadius`, `SharpenDetail`, `SharpenEdgeMasking` | 0–150 · 0.5–3 · 0–100 · 0–100 |
| Ruido manual | `LuminanceSmoothing`, `LuminanceNoiseReductionDetail`, `LuminanceNoiseReductionContrast`, `ColorNoiseReduction`, `ColorNoiseReductionDetail`, `ColorNoiseReductionSmoothness` | 0–100 |
| Lente | `LensProfileEnable` (0/1), `LensManualDistortionAmount` (−100…+100), `AutoLateralCA` | |
| Transform | ver 05 | |
| Viñeta | `PostCropVignetteAmount` (−100…+100), `…Midpoint`, `…Feather`, `…Roundness`, `…Style` | |
| Grano | `GrainAmount`, `GrainSize`, `GrainFrequency` (rugosidad) | 0–100 |
| Recorte | `CropTop/Left/Bottom/Right` (0–1), `CropAngle` (±45°) | |

Curva: pares `[x, y]` enteros 0–255 con x estrictamente creciente; la herramienta añade (0,0) y (255,255). S suave: `[64, 52], [192, 206]`.

## Reglas de aplicación
1. Snapshot (`create_snapshot` con nombre descriptivo) antes de Denoise, recortes fuertes, `reset_develop` o lotes.
2. Bloques coherentes y `get_photo_preview` entre bloques, no tras cada slider.
3. Lote con preview gate: aplica a una foto → preview → `copy_develop_settings` con lista `settings` explícita (sin recorte, máscaras ni spots salvo petición) o `set_develop_settings` con `photo_ids`. Aunque la luz sea la misma, la exposición puede variar entre tomas: revisa una muestra tras sincronizar.
4. Lee antes y después (`get_develop_settings fields='all'`) para confirmar lo aplicado; `get_tone_curve` para curvas.
5. `apply_auto`: úsalo como segunda opinión, no como resultado final.

## Máscaras
| Herramienta | Uso |
|---|---|
| `add_ai_mask` `selection_type=subject` | separar el motivo |
| `sky` | cielo |
| `background` | fondo (inverso del motivo) |
| `people` | personas (puede pedir elegir persona o partes) |
| `objects` | objeto concreto, con descripción |
| `landscape` | vegetación, agua, montaña… |
| `add_local_adjustment` `mask_type=linear` | degradado: cielo, suelo, bandas de luz |
| `mask_type=radial` | foco sobre un punto |
Geometría de `add_local_adjustment`: `center_x`/`center_y` (0–1), `angle` (0 = arriba), `span` (0.02–2), `radius`/`radius_x`/`radius_y` (0.01–1), `feather` (0–100), `invert`. Pon `name` cuando haya varias.
Sliders locales (`set_mask_adjustments` y el bloque `adjustments` de `add_ai_mask`): `exposure` (±5 EV), `contrast`, `highlights`, `shadows`, `whites`, `blacks`, `clarity`, `dehaze`, `saturation`, `sharpness`, `texture`, `vibrance`, `temperature`, `tint`, `noise_reduction` (±100). `list_masks` da el `correction_id` que necesita `set_mask_adjustments`. Halos o bordes duros en máscaras IA: controles Feather y Edge de la máscara (Lightroom Classic 15.5+).
Patrón retrato: `people` con `exposure` +0.2, `shadows` +12, `saturation` −6; nitidez de ojos en un radial pequeño aparte.
Patrón paisaje: `sky` con `exposure` −0.6, `highlights` −20, `saturation` +12, `clarity` +8.

## Denoise con IA (`ai_denoise`)
Resumen de 04: solo RAW; en Lightroom Classic 14.4 o posterior es un ajuste del panel Detalle, no destructivo y sin DNG; antes creaba un DNG nuevo. La ruta nativa del MCP (menú Photo > Enhance por pulsaciones de teclado) depende de la versión, del idioma del menú y de Windows; si no se verifica, cae en `manual_fallback`. Informa siempre del `method` usado. Parámetros: `menu_keys` (por defecto `%pe`), `confirm_keys` (`{ENTER}`), `window_title`; `fallback` = `manual` (recomendado) o `none`.

## Lectura, medición y exportación
- `get_photo_preview`: small 240 px, medium 640, large 1024. Es la verificación visual obligatoria antes de propagar.
- `get_spots` / `add_spots`: polvo de sensor, coordenadas 0–1.
- Medir una foto del catálogo: `export_photos` a JPEG sRGB (calidad 95+) en una carpeta temporal y `photo-metrics` sobre esa copia.
- `export_photos`: jpeg/png/tiff/original, `quality`, `width`/`height`, `on_existing` (rename/overwrite/skip), `watermark` (preset exacto; `list_watermarks`). Lightroom no pregunta al sobrescribir: no uses `overwrite` sin confirmación.

## Evidencia y culling
- `get_photo_stats` (1–20 fotos): histograma de 64 bins, luminancia media, fracciones de clipping y nitidez del **JPEG renderizado** (no del sensor). Sirve para decidir antes de gastar un render y para comparar antes/después. `complete=false` + `remaining_ids` si se agota el plazo.
- `rank_by_sharpness` (1–20 fotos): ordena por nitidez medida; solo comparable dentro de una misma escena. Con `apply_ratings` marca 5★ a la mejor y 1★ al resto.
- `get_photo_previews` (1–20): adjunta varias previsualizaciones de una vez, con `image_index` por foto; tope de 6 imágenes / 8 MiB por llamada.
- `find_duplicate_groups` (1–100): agrupa duplicados y ráfagas por dHash + hora de captura RAW.
- `summarize_develop_settings`: medianas por cámara y banda ISO sobre tus fotos mejor puntuadas (solo lectura).

## Instantáneas y undo
- `create_snapshot` (con `replace`), `list_develop_snapshots`, `apply_develop_snapshot` y `delete_develop_snapshot`: el ciclo completo. Aplicar una instantánea pisa los ajustes actuales: es destructivo y pasa por la compuerta de confirmación.
- `undo_last_step` deshace **un** paso del historial COMPARTIDO con el usuario (puede incluir una acción suya o de otro plugin): exige `confirm=true`.

## Compuerta de herramientas destructivas
`reset_develop`, `clear_spots`, `remove_mask`, `remove_from_catalog`, `apply_develop_snapshot`, `delete_develop_snapshot`, `undo_last_step` y `delete_spot` piden confirmación humana. Si el cliente no puede mostrar el diálogo, el servidor las rechaza salvo que el usuario haya activado `LIGHTROOM_MCP_ALLOW_MODEL_CONFIRM=1`. Un rechazo así no es un error de la herramienta.

## Filtros del servidor
- `LIGHTROOM_MCP_READ_ONLY=true`: oculta y rechaza toda herramienta que escribe.
- `LIGHTROOM_MCP_TOOLSETS=core,develop,masks,all`: limita las familias publicadas (`core` siempre incluido).
- `LIGHTROOM_MCP_TOOLS`: lista explícita por nombre.

## Argumentos que conviene conocer
- `search_photos`, `get_selected_photos` y `get_collection_photos` aceptan `include_path=false` para ahorrar contexto.
- `get_photo_metadata` acepta `sections=["developSettings","masks"]`: sin `sections` devuelve el resumen compacto de siempre.
- `set_develop_settings` acepta `items=[{photo_id, settings}]` (hasta 100 fotos en una escritura) además de `photo_id`+`settings`.
- `copy_develop_settings` y `apply_develop_preset` aceptan `dry_run=true`.
- `export_photos` acepta `preset_name`/`preset_folder` (de `list_export_presets`): el preset aporta formato, calidad, tamaño, espacio de color, subcarpeta y colisiones; los argumentos explícitos mandan.
- `export_photo_metadata`: metadatos de hasta 1000 fotos a un JSON en disco (`destination`, `overwrite`).

## Máscaras (herramientas nuevas)
`delete_masks` (borra varias por id), `invert_mask` (`in_place` o `copy`), `combine_mask` (`add`/`subtract`/`intersect`; el componente combinado se guarda con `MaskBlendMode` 0 = sumar, 1 + `MaskValue=0` = restar, 1 + `MaskInverted=true` = intersectar), `add_brush_strokes` (más dabs a un `Mask/Paint` existente), `update_gradient_mask` (mueve/redimensiona una máscara linear o radial), `create_mask_batch` (la misma máscara local en 1–20 fotos), `set_mask_curves` (curva tonal local) y `edit_mask_point_colors` (rango de color).

`add_local_adjustment` acepta también `mask_type="brush"` con `dabs=[{x,y}…]` y `radius`. Todas las escrituras de máscara pasan por el escritor guardado: valida la versión de Lightroom, relee y **revierte** si el cambio no se conservó.

## Spots modernos
`get_spots` lista también las entradas de `RetouchAreas` (Generative Remove): índice combinado, `source="retouch_areas"`, máscaras y dabs. `delete_spot` borra un area y `update_spot` acepta `params.opacity` sobre ella. En 16.0.1 Lightroom descarta los spots *creados* por el plugin (`add_spots` lo reporta honestamente); los existentes sí se pueden editar/borrar.

## Organización
- Colecciones: `remove_from_collection`, `delete_collection` (las fotos quedan en el catálogo), `organize_collection` (rating/bandera/etiqueta/keywords a TODA una colección, verificado por foto, hasta 5000), `get_smart_collection` y `update_smart_collection` (reglas y nombre).
- Keywords: `rename_keyword`, `remove_keyword_subtree`, `auto_keyword` (deriva keywords de fecha/cámara/lente/ciudad con `dry_run`).
- Metadatos: `batch_metadata` (incluye `rightsUsageTerms`, `creatorUrl`, `copyrightInfoUrl`, `altText`, `extendedDescription`), `set_gps` (con altitud opcional), `set_location` (campos IPTC de ubicación).
- `set_ai_metadata` / `get_ai_metadata`: puntaje y motivo privados del plugin, no tocan IPTC ni keywords.

## Lens Blur
`get_lens_blur` / `set_lens_blur` (LrC 13.3+, Process Version 3+). Abre el panel con `revealPanel("lensBlurPanel")` y espera el cálculo de profundidad antes de escribir: sin eso el controlador ignora los valores.

## Evita
- `reset_develop scope='all'` sin snapshot.
- Dar un valor Kelvin a un archivo renderizado o una escala relativa a un RAW.
- Presentar como hecho algo que una herramienta no devolvió.
- Escribir una herramienta destructiva sin que el usuario haya confirmado.
