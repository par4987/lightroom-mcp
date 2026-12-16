# Diff contra el upstream y plan de funcionalidad

**Fecha:** 2026-12-10 · **Nuestro fork:** 3.5.0 (`@pired/lightroom-mcp`, en desarrollo; 3.4.0 es la publicada) · **Upstream:** `Automaat/lightroom-mcp` v0.27.0 / `main`

Este documento responde a una pregunta concreta: ¿seguimos añadiendo funcionalidad a nuestro MCP o migramos al "oficial" de Adobe? La respuesta es **seguir con el nuestro y usar el upstream como fuente de cherry-picks**. Adobe no ofrece hoy nada que sustituya el acceso al catálogo local de Lightroom Classic.

## Por qué no migrar al conector oficial

Hay tres cosas distintas que se llaman "integración de Adobe con Claude":

| Producto | Qué hace | ¿Toca nuestro catálogo? |
| --- | --- | --- |
| **Adobe for Claude** (llamado *Adobe for creativity* al lanzarse el 2026-04-28, renombrado *Adobe* en septiembre). MCP remoto en `adobe-creativity.adobe.io/mcp`, 50–109 herramientas. | Edita fotos **subidas** y assets de Creative Cloud: color, luz, presets de Lightroom, recorte, redimensionado, Firefly, Stock, PDF, vídeo. | **No.** Adobe advierte que "no incluye todas las funciones de cada app". Es edición nivel Express/Firefly, no Revelar de Classic. |
| **MCP local de Creative Cloud** (anunciado en MAX, 2026-11-10). | Un agente externo edita archivos nativos, dejando capas/vectores/secuencias editables. | **No**, y además **Lightroom no figura en la lista**: Photoshop, Illustrator, Premiere y After Effects. Private beta en **early 2027**; Adobe no ha anunciado fecha para Classic. |
| **Lightroom API** (documentada en junio de 2026; `/v2/catalog`, assets, albums). | API REST de **Lightroom cloud**, con `X-API-Key` y bearer token IMS. | **No**: es el ecosistema nube, no el `.lrcat` local. |

Conclusión: el conector oficial es un **complemento** para Firefly, Stock, Express, PDF y vídeo. No es un reemplazo, y migrar significaría perder justo lo que este proyecto hace: editar el catálogo abierto en Lightroom Classic con precisión de parámetro.

Lo que sí pasó en Classic mientras tanto: **LrC 16.0** (2026-11-10) añadió Glow, Vectorscope, Color Grading dentro de máscaras, máscaras de profundidad generadas, blemish removal, filtros de importación y limpieza de historial. El SDK sigue siendo Lua y las develop settings siguen marcadas como *experimental*. En 15.6 Adobe corrigió una race condition entre `photo:applyDevelopPreset()` y `catalog:updateAISettings()`, que afecta directamente a nuestro flujo de presets con AI masks.

## Inventario: 94 contra 72 herramientas

Método: descarga de `server/src/tool-contracts.ts` de `main` y extracción de todos los `name:`; comparación de conjuntos. No es una estimación.

| | Cantidad |
| --- | --- |
| Herramientas en nuestro fork | **94** |
| Herramientas en upstream v0.27.0 | **72** |
| Compartidas (mismo nombre) | **59** |
| Solo en nuestro fork | **35** |
| Solo en upstream | **13** |

(Actualizado el 2026-11-29: `get_photo_stats`, `find_duplicate_groups` y `summarize_develop_settings` pasaron de "solo upstream" a compartidas.)

### Lo que es solo nuestro (29)

`add_ai_mask`, `add_local_adjustment`, `add_range_mask`, `add_spots`, `ai_denoise`, `apply_auto`, `batch_metadata`, `clear_spots`, `create_collection_set`, `create_snapshot`, `get_develop_settings`, `get_photo_status`, `get_spots`, `get_tone_curve`, `list_watermarks`, `manage_view_filter`, `navigate_photo`, `read_local_adjustments`, `remove_from_catalog`, `remove_mask`, `reset_develop`, `rotate_photo`, `select_photos`, `set_flags`, `set_noise_reduction`, `set_rating`, `set_tone_curve`, `set_white_balance`, `toggle_mask_overlay`.

**No son 29 carencias del upstream.** La mayoría son la misma capacidad con otro nombre:

| Nuestro nombre | Equivalente upstream | Veredicto |
| --- | --- | --- |
| `ai_denoise` | `apply_denoise` | Conservar el nuestro: denoise nativo por menú con fallback manual e informe `native`/`manual_fallback`. |
| `add_ai_mask` / `add_range_mask` | `create_mask` / `create_range_mask` | Equivalente funcional; el upstream añade `type: "people"/"landscape"` con guard de versión. |
| `add_local_adjustment` / `read_local_adjustments` | `create_gradient_mask` / `create_brush_mask` / `get_mask` / `set_mask_adjustments` | El upstream es **más capaz**: pincel, curvas y Point Color; nosotros solo gradiente/radial. |
| `get_spots` / `add_spots` / `clear_spots` | `list_spots` / `update_spot` / `delete_spot` | El upstream **no crea spots**: su README documenta que el SDK no expone creación con herramientas de curación. Nuestro `add_spots` es una capacidad propia. |
| `set_tone_curve` / `get_tone_curve` | `set_mask_curves` (curvas **locales**, no globales) | Conservar: curva tonal global nuestra, curvas de máscara del upstream. |
| `create_snapshot` | `create_develop_snapshot` + `list/apply/delete_develop_snapshot` | El upstream cubre el ciclo completo; nosotros solo creamos. |
| `set_flags` / `set_rating` | `set_rating_and_flag` | El upstream lo unifica y reporta `missing`. |
| `batch_metadata` | `set_metadata` + `set_ai_metadata` | El upstream separa IPTC de metadatos privados de IA. |
| `reset_develop` | `reset_develop_adjustments` | Equivalente; el upstream exige `confirm: true`. |
| `remove_from_catalog` | `remove_photos_from_catalog` | El nuestro está documentado como **Windows-only** y usa teclado; el upstream anuncia LrC 14.3+ sin esa restricción. Candidato a portar. |
| `create_collection_set` | `create_collection` con ruta `Trips / 2026` | Misma capacidad, distinta interfaz. |
| `get_develop_settings` | `get_photo_metadata` con `sections: ["developSettings"]` | Conservar: nuestra herramienta directa es más simple para el bucle edit→verificar. |
| `select_photos`, `navigate_photo`, `manage_view_filter`, `toggle_mask_overlay`, `list_watermarks`, `get_photo_status`, `set_white_balance`, `set_noise_reduction`, `apply_auto`, `rotate_photo` | Sin equivalente directo | Capacidades propias. Mantener. |

### Lo que es solo del upstream (45), por prioridad

**P0 — seguridad y compatibilidad**

- `LIGHTROOM_MCP_READ_ONLY` y `LIGHTROOM_MCP_TOOLSETS=core|develop|masks|all`: ocultan y **rechazan** herramientas destructivas antes de que lleguen al plugin. Hoy nuestro único filtro es `LIGHTROOM_MCP_TOOLS` (lista de nombres) y no hay un modo solo lectura global. Encaja con la elicitation pendiente de las 4 herramientas destructivas: hoy `confirm: true` lo puede cruzar solo el modelo.
- `GuardedMaskWrite.lua`: comprueba versión de LrC y formato de máscaras antes de escribir, y revierte si la lectura no coincide. El upstream lo declara explícitamente para **LrC 15.6 y 16.0**. Escribir máscaras sin este guard en 16.x es el riesgo más alto para las ediciones del catálogo. **Adaptado en 3.3.0** (sin allowlist de versión de proceso —validamos la estructura real— y con tipos de máscara desconocidos tratados como opacos).
- `remove_photos_from_catalog` con selección en la carpeta de origen, reintento de 30 s y restauración de módulo/selección. **Adaptado en 3.3.0** conservando nuestro helper SendKeys de Windows.

**P1 — verificación del bucle de edición**

- `get_photo_stats`: histograma de luminancia del JPEG renderizado, fracciones de clipping, luminancia media y nitidez, hasta 20 fotos con errores por foto. Refuerza `photo-edit-loop`: hoy decidimos mirando el render; con esto podemos decidir antes de re-renderizar. **Portado en 3.3.0** (la matemática de píxeles vive en el servidor con `jpeg-js`; el plugin solo renderiza).
- `summarize_develop_settings`: medianas y rangos por cámara e ISO (4 bandas), solo lectura, sobre hasta 200 fotos. **Portado en 3.3.0** como `HandlerStyleSummary.lua`.

**P1 — robustez en herramientas ya compartidas**

- `dry_run: true` en `copy_develop_settings` y `apply_develop_preset` (2 apariciones en el contrato upstream; **0** en el nuestro). **Portado en 3.3.0**: en `copy` compara destino por destino y lista las claves que cambiarían (detalle acotado a 10, con totales); en `apply_preset` resuelve preset y fotos y advierte que el SDK solo revela los ajustes del preset al aplicarlo.
- `items: [{photo_id, settings}]` en `set_develop_settings`: hasta 100 fotos en una escritura, validación completa previa y errores que nombran `items.1`. **Portado en 3.3.0** (el contrato usa `oneOf`: o `photo_id`+`settings` o `items`, nunca ambos).
- `include_path` en `search_photos`, `get_selected_photos` y `get_collection_photos` (3 apariciones; 0 en las nuestras). Las filas por omisión dejaron de traer `path`. **Portado en 3.3.0 con el default invertido a propósito**: en nuestro fork `include_path` es `true` por defecto, porque todas las instalaciones existentes ya reciben `path`; ponerlo en `false` lo omite.
- `sections: ["developSettings"|"masks"]` en `get_photo_metadata` (4 apariciones; 0 en las nuestras), con grupo `lensProfile` de solo lectura. **Portado en 3.3.0 sin `lensProfile`**: omitir `sections` mantiene el resumen compacto de siempre; una lista explícita (incluso vacía) selecciona las secciones exactas.
- Mayor rigor de paginación: `limit` aparece 25 veces en el upstream contra 12 en nuestro fork; `list_develop_presets` pagina con `limit`/`offset` hasta `has_more: false`.
- `confirm` aparece 17 veces en el upstream contra 11 en el nuestro.

**P2 — funcionalidad nueva**

- `find_duplicate_groups` (dHash + timestamp de captura) — **portado en 3.3.0**; `set_ai_metadata`/`get_ai_metadata` (notas privadas, no keywords), `match_photo_style`, `undo_last_step` — **portados en 3.3.0**.
- `set_gps`, `set_location` — **portados en 3.3.0**; `set_metadata` ya está cubierto por nuestro `batch_metadata`; `rename_keyword`, `remove_keyword_subtree` pendientes.
- `create_mask_batch` (hasta 200 fotos), `combine_mask`, `invert_mask`, `edit_mask_point_colors`, `delete_masks`.
- `list_spots`/`update_spot`/`delete_spot`, `get_lens_blur`/`set_lens_blur`, `export_photo_metadata`, `list_export_presets`, `get_folder_photos`, `delete_collection`, `remove_from_collection`.

**Deliberadamente no copiar:** el upstream documenta como límites del SDK la lectura de píxeles/histogramas crudos del sensor (su `get_photo_stats` mide el JPEG renderizado), fusión HDR/panorama, Super Resolution, Assisted Culling, Dust Removal y Render to DNG. No hay herramienta que los habilite mágicamente.

## Plan de cherry-pick

**Estado de la fase 1 (2026-11-29):** implementada. `LIGHTROOM_MCP_READ_ONLY` (default `false`) y `LIGHTROOM_MCP_TOOLSETS` (`core|develop|masks|all`, default `all`, `core` siempre incluido) filtran `tools/list` **y** rechazan el dispatch de herramientas no publicadas. A diferencia del upstream, el default sigue siendo `all`: pasar a `core` por defecto habría roto cada instalación existente. Las herramientas quedaron clasificadas en un mapa con un test que falla si aparece una nueva sin clasificar.

Para las 4 herramientas destructivas (`reset_develop`, `clear_spots`, `remove_mask`, `remove_from_catalog`): si el cliente declara elicitation, el servidor pide confirmación al usuario —en 2025-era vía `elicitInput`, en 2026-era vía `inputRequired`, con `requestState` firmado con HMAC y ligado a herramienta+argumentos—; un decline/cancel nunca ejecuta. Si el cliente **no** declara elicitation, la escritura se rechaza antes del dispatch con un mensaje accionable. `LIGHTROOM_MCP_ALLOW_MODEL_CONFIRM=1` es el opt-in explícito que devuelve el comportamiento anterior (el modelo confirma con `confirm: true`), con la guardia del plugin todavía vigente. Los tres switches son estrictos: un valor inválido falla el arranque.

Nota de keep: nuestro servidor conecta un `Server` de bajo nivel por stdio sin `server/discover`, así que por ahora la era negociada es 2025 y la ruta real es `elicitInput`; la rama `inputRequired` queda cubierta por tests unitarios y lista para cuando se migre a `serveStdio`.

| Fase | Cambio | Criterio de aceptación |
| --- | --- | --- |
| 1 | Modo solo lectura + toolsets + resolver la elicitation de las 4 herramientas destructivas | Un host sin `elicitation` no puede ejecutar una escritura sin confirmación humana; `READ_ONLY` bloquea antes del dispatch. |
| 2 | Guard de máscaras para LrC 15.6/16.0 + refuerzo de `remove_from_catalog` | Verificar la versión real de Classic instalada; revertir una escritura fallida de máscara sin tocar fotos de trabajo. (Duplicados/borrado de spots se mueven a la fase 5.) |
| 3 | `get_photo_stats` + `summarize_develop_settings` | El skill `photo-edit-loop` usa el histograma como evidencia previa al render; `size_usable` sigue siendo el gate final. |
| 4 | `dry_run`, `items`, `include_path`, `sections`, paginación | Contratos nuevos con tests, sin cambiar el nombre de las 27 herramientas compartidas. |
| 5 | Resto de P2, una herramienta por release | Cada una con spec Lua + contrato + validación en vivo sobre copia virtual. |

**Estado (2026-11-29):** con LrC **16.0.1** confirmada, adelanté el primer slice de la fase 2: `add_range_mask` con `range_type: "depth"` se rechaza ahora en 16.x antes de cambiar de módulo o escribir nada. Adobe rellena `LuminanceDepthSampleInfo` incluso en fotos sin mapa de profundidad, así que en 16.x no podemos distinguir una máscara de profundidad real de una máscara vacía que parece válida. Luminancia y color siguen disponibles; 15.6 conserva `depth`. Cubierto por 4 specs nuevos, incluido un guard que lee el fuente para que quitar la comprobación de versión falle el suite. Como 3.2.6 ya está publicado, este cambio va en **3.3.0**.

**Estado de la fase 2 (2026-11-29):** implementada y validada, dentro de **3.3.0** (sin publicar). Nuevo `plugin/LightroomMCP.lrplugin/GuardedMaskWrite.lua`: toda escritura directa de `MaskGroupBasedCorrections` (`add_local_adjustment`, `set_mask_adjustments`, los ajustes de `add_ai_mask`/`add_range_mask` y `remove_mask` vía `Corrections.write`) pasa por: versión de LrC comprobada (`15.6`/`16.0`, que cubre 16.0.1), validación de tipos de los campos conocidos, lectura diferida hasta 3 s y **reversión automática** si lo leído no coincide con lo escrito. Los campos desconocidos de Adobe se tratan como opacos y se comparan antes/después, no se rechazan; las máscaras `Mask/Image` (AI) son opacas por diseño. `compareEntries` tolera los campos de contabilidad que Lightroom reescribe y las listas numéricas con otro espaciado. Ninguna rama usa `pcall` llano donde hay `LrTasks.sleep`: el guard se envuelve con `LrTasks.pcall`.

`remove_from_catalog` conserva el helper SendKeys (el SDK no puede borrar entradas) pero ahora captura módulo, fuentes, foto activa y selección antes de tocar nada; cambia a `library` + grid; selecciona con reintento acotado de 30 s verificando foto activa **y** selección exacta; vuelve a verificar justo antes de enviar teclas; y restaura la vista tras éxito o fallo sin enmascarar el resultado original (en éxito añade `selection_restored`; en fallo añade la nota de restauración al error). Si la selección no estabiliza, se emite el error **antes** de escribir el script: no se envía ninguna tecla. 16 specs nuevos entre ambos módulos; `GuardedMaskWrite_spec.lua` cubre reversión correcta, reversión fallida y formatos desconocidos.

**Validación en vivo (2026-11-29, LrC 16.0.1):** con el plugin instalado desde `dist`, `add_range_mask(range_type=depth)` se rechazó antes de crear nada; `add_local_adjustment` → `list_masks` → `set_mask_adjustments` → `remove_mask` pasaron sobre una copia virtual (guard: versión aceptada, read-back y recompute OK). `remove_from_catalog` eliminó esa copia virtual con `selection_restored: true`; el original `274017` quedó intacto y no quedaron artefactos. Un primer intento no removió nada porque la fuente activa no contenía la foto: tras activar las carpetas de las fotos (nuevo `sourcesForPhotos`) el borrado funcionó, que es exactamente el caso que el port quería cubrir. El plugin quedó instalado en `%APPDATA%\Adobe\Lightroom\Modules\LightroomMCP.lrplugin` (backup de la versión anterior en `%TEMP%\opencode\lightroom-mcp-plugin-backup-*`).

**Estado de la fase 3 (2026-11-29):** implementada en **3.3.0** (sin publicar), junto con un slice de la fase 5. Tres herramientas nuevas, todas de solo lectura:

- `get_photo_stats` y `find_duplicate_groups`: el plugin solo **renderiza** un preview por foto (`HandlerPreview.getPhotoStats` / `findDuplicateGroups`, uno a uno); el servidor decodifica el JPEG con `jpeg-js` y calcula histograma/luminancia/nitidez/dHash (`server/src/photo-stats.ts`, `server/src/duplicate-groups.ts`). El loop por foto y el deadline de 25-90 s viven en el servidor, así que un render colgado conserva lo ya medido y devuelve `remaining_ids`. Misma razón que el upstream: el sandbox de Lua no tiene decodificador de imágenes.
- `summarize_develop_settings`: `HandlerStyleSummary.lua`, mediana/min/max por cámara y banda ISO, con `min_rating`, `exported_only` y `max_photos`. A diferencia del upstream, `findPhotos` corre fuera del gate de lectura (regla de Windows, #124) y `isExported` se lee por foto con pcall: si la versión no conoce la clave, la foto se conserva y se cuenta en `exported_check_unavailable`.
- `jpeg-js@0.4.4` es la única dependencia nueva (JS puro, misma que usa el upstream).
- 13 specs Lua nuevos y 23 tests TS nuevos; el manifest de `.mcpb` se actualizó para no derivar.

**Estado del resto de la fase 4/5 (2026-11-29):** `dry_run`, `items`, `include_path` y `sections` portados (ver arriba). Se sumaron además 9 herramientas: `set_gps`, `set_location`, `list_develop_snapshots`, `apply_develop_snapshot`, `delete_develop_snapshot`, `undo_last_step`, `set_ai_metadata`, `get_ai_metadata` y `match_photo_style`. El ciclo de snapshots extiende `create_snapshot` (ahora `replace` + id leído de vuelta): el SDK expone `snapshotID` visible pero `deleteDevelopSnapshot()` toma el `id_global`, así que el borrado se niega si el build no lo expone en vez de adivinar. `apply_develop_snapshot`, `delete_develop_snapshot` y `undo_last_step` se clasifican como destructivas: pasan por la confirmación humana de la fase 1 y por el modo solo lectura. `undo_last_step` deshace el historial COMPARTIDO con el usuario, por eso exige `confirm: true` y lo advierte.

**Validación en vivo del lote (2026-12-08, LrC 16.0.1):** sobre copias virtuales. Funcionaron `include_path`, `dry_run` (copy y preset), `items[]` (2 fotos), `sections` (180 claves con developSettings, máscaras aparte, default compacto intacto), `match_photo_style` (con snapshot previo), `set_gps` (verificado), `set_ai_metadata`/`get_ai_metadata` y `delete_develop_snapshot`. Dos hallazgos reales corregidos: los campos privados de IA necesitan `LrMetadataProvider` declarado en `Info.lua` (nuevo `AiMetadataDefinition.lua`), y `deleteDevelopSnapshot` no borra nada en 16.0.1 salvo que la foto esté activa en Revelar (ahora se activa y se restaura la vista; además se prueban los dos ids posibles y solo se declara éxito cuando la lista ya no la tiene). Limitación que queda: las escrituras IPTC de texto (`title`, `city`, …) son rechazadas por 16.0.1 con `Unknown key`, también en el `batch_metadata` preexistente; GPS no. Al terminar se quitaron las copias virtuales de prueba (0 artefactos).

**Sexto lote (2026-12-09, 73 herramientas):** `remove_from_collection`, `delete_collection`, `get_folder_photos`, `rename_keyword` y `remove_keyword_subtree`. Validado en vivo: `get_folder_photos` (137 fotos de una carpeta), alta/remoción/borrado de una colección de prueba, renombrado de keyword sin cambio de nombre, y `remove_keyword_subtree` quitando un keyword existente de una copia virtual (el original quedó intacto). Tres falsos negativos de verificación corregidos al medirlos: dentro del write gate Lightroom sirve la pertenencia previa (colección y keywords), así que la verificación corre después del gate con reintento acotado; y `list_keywords` devolvía entradas sin nombre porque el acceso a keywords cede el turno y estaba en un `pcall` llano (ahora `LrTasks.pcall`, dentro del gate de lectura). Quedan 28 herramientas del upstream sin portar, casi todas variantes de nombre de las nuestras o del grupo de máscaras avanzadas (`combine_mask`, `create_mask_batch`, `edit_mask_point_colors`), spots (`update_spot`, `delete_spot`), lens blur, presets de exportación y `export_photo_metadata`.

**Séptimo lote (2026-12-09, 75 herramientas):** `delete_masks` e `invert_mask`, ambas por la vía de la tabla guardada (no la UI de Revelar) con `GuardedMaskWrite`. `invert_mask` soporta `in_place` y `copy` (duplica el componente con un `MaskID` nuevo y la inversión opuesta). Validado en vivo sobre copia virtual: inversión en el lugar verificada por `list_masks` (`inverted=true`), copia creada con id nuevo, y `delete_masks` borrando ambas (`2 -> 0`, `verified=true`). El upstream las implementa por `LrDevelopController` (requiere Revelar y máscara seleccionada); la escritura directa con guard es más simple y la validación en 16.0.1 confirmó que Lightroom conserva `MaskInverted`.

**Octavo lote (2026-12-09, 78 herramientas):** `update_spot`, `delete_spot` y `export_photo_metadata`. Validado en vivo: `export_photo_metadata` escribió un JSON real (472 bytes) con keywords y lo verificó por tamaño; `update_spot`/`delete_spot` quedaron cubiertos por specs y `add_spots` demostró en vivo que en 16.0.1 Lightroom **descarta** las entradas de `RetouchInfo` escritas por el plugin (deja `EnableRetouch=true` y cero entradas). Ahora los tres (más `add_spots`/`clear_spots`) fuerzan un recomputo y verifican el estado final: reportan el descarte en vez de un éxito falso. `update_spot` expone geometría (x, y, radio, tipo, origen), no opacidad: los grupos finales del string de spot no están etiquetados y adivinarlos podría corromper un spot. Quedan 23 entradas del upstream, casi todas variantes de nombre o del grupo avanzado de máscaras/pincel/lens blur/presets de exportación.

**Noveno lote (2026-12-09, 79 herramientas):** `get_photo_previews`, previews en lote para culling. El plugin renderiza una foto por pedido (reutiliza el pipeline de `get_photo_preview` con tamaño configurable); el servidor arma el lote con deadline de 60 s, adjunta hasta 6 imágenes / 8 MiB, indexa cada foto (`image_index`) y aísla los errores. Validado en vivo: dos fotos devolvieron dos bloques de imagen (68 012 bytes) con índices 1 y 2.

**Décimo lote (2026-12-09, 81 herramientas):** `update_gradient_mask` y `create_mask_batch`. La primera mueve/redimensiona una máscara linear o radial existente conservando sliders, rotación, inversión y feather no indicados; la segunda repite la misma máscara local en 1-20 fotos con errores aislados y deadline. Validado en vivo: mover una radial (Left/Right/Top/Bottom nuevos) y un batch linear de 2 fotos. El guard encontró un bug preexistente: a una máscara linear se le ponían los defaults radiales `Midpoint/Roundness/Version`, que Lightroom descarta, y la escritura entera se revertía. Ahora esos defaults solo se aplican a máscaras radiales; los campos que vienen de un template se siguen clonando.

**Investigación de formatos estructurados (2026-12-09):** escaneadas 60 fotos de la carpeta de pruebas buscando muestras ya guardadas de spots (`RetouchInfo`) y máscaras de pincel (`Mask/Paint`): solo aparecieron 2 `Mask/Image`, ninguna muestra. Sin un ejemplo real no se portan esos formatos: el string de spot no etiqueta sus grupos finales y los dabs del pincel tienen un esquema propio. Se necesita una sesión de Lightroom con una copia virtual donde se dibuje a mano un spot y una máscara de pincel; después se leen las estructuras y se implementan sin adivinar.

**Lens Blur (2026-12-10):** portado y validado. La receta que funciona en LrC 16.0.1 es: activar la foto en Revelar, `LrDevelopController.revealPanel("lensBlurPanel")` (sin el panel abierto los controles no existen y `setValue` es un no-op silencioso), `setValue("LensBlurActive", 1)` y ESPERAR a que termine el cálculo de profundidad antes de escribir los sliders (si no, la activación los absorbe: amount=20 volvía como el default 50). Ni el booleano del upstream ni el `1/0` de varunkumar alcanzan por sí solos, y la variante con write gate que usa varunkumar contradice nuestra medición de que anidar comandos del controlador en un gate es rechazado. Nuestra versión además verifica contra lo guardado en `LensBlur`.

**Undécimo lote (2026-12-09, 82 herramientas):** con una muestra real dibujada a mano por el usuario se destrabaron los formatos estructurados:

- **RetouchAreas**: Lightroom 16.x guarda los borrados modernos (incluye Generative Remove) en `RetouchAreas`, no en `RetouchInfo`. Nuestro `get_spots` reportaba 0 spots para una foto que visiblemente tenía uno: ahora lee ambas fuentes con índices combinados, y `clear_spots` limpia las dos. `delete_spot` sobre un area y `update_spot` de su `Opacity` funcionan y se validaron en vivo (el area se borró de una copia virtual).
- **Máscara de pincel**: es un `Mask/Aggregate` con hijos `Mask/Paint` (`Dabs` = `"d x y"`, más `Radius`, `Flow`, `CenterWeight`). Nuevo `add_brush_strokes`, que agrega dabs a un pincel existente vía el guard: validado en vivo (69 → 71 dabs). Crear un pincel desde cero exigiría inventar el wrapper agregado y sus digests, así que no se hace. `findMaskComponent` ahora busca dentro de agregados anidados.

Con esto quedan **19 entradas del upstream**, casi todas variantes de nombre de herramientas nuestras o `combine_mask`/`set_mask_curves`/`edit_mask_point_colors`/`list_export_presets`.

**Duodécimo lote (2026-12-09, sin herramientas nuevas):** `add_local_adjustment` acepta `mask_type: "brush"` con `dabs` y `radius`, así que también funciona a través de `create_mask_batch`. Se valida en vivo en dos copias virtuales: con un pincel existente como template (2 máscaras) y sin template, armando el `Mask/Aggregate` + `Mask/Paint` desde cero (1 máscara) -- Lightroom 16.0.1 aceptó ambas y el guard las verificó tras recomputo. La estructura se aprendió de una muestra dibujada a mano: el aggregate contiene uno o más `Mask/Paint` con `Dabs` = `"d x y"`, `Radius`, `Flow` y `CenterWeight`.

**Decimotercer lote (2026-12-10, 83 herramientas):** `organize_collection`, una herramienta propia (no del upstream) para etiquetar y calificar un álbum entero: rating, bandera, etiqueta de color y alta/baja de keywords sobre todas las fotos de una colección en una sola escritura, verificando campo por campo. La membresía se captura ANTES de escribir (una colección inteligente puede cambiar cuando cambian los ratings) y se limita a 5000 fotos por llamada. Validado en vivo sobre dos copias virtuales dentro de una colección de prueba: rating, bandera y keywords se verificaron; `color_label` no persiste en esta instalación de LrC 16.0.1 (el `set_color_label` preexistente tampoco: Lightroom acepta la clave `label` y la descarta), y la herramienta lo reporta como mismatch en vez de fingir éxito.

**Decimocuarto lote (2026-12-10, 85 herramientas):** `get_smart_collection` y `update_smart_collection` completan el ciclo de las colecciones inteligentes (crear ya existía). Un módulo compartido, `CollectionRules.lua`, traduce reglas ↔ `searchDesc` para que crear, leer y actualizar no diverjan. Validado en vivo de punta a punta: crear con 2 reglas (union), leer (73 fotos), renombrar y reemplazar reglas (intersect, 1 regla), releer (7 fotos) y borrar. Tres bugs reales corregidos al medirlo: `createSmartCollection` cedía el turno dentro de un `pcall` llano (ahora `LrTasks.pcall`); los valores numéricos se guardaban como texto y el motor de búsqueda de Lightroom fallaba con "attempt to compare string with number" (ahora se conserva el tipo); y el nombre se leía fuera del gate de lectura (ahora dentro). El conteo de fotos de `get_smart_collection` va en `pcall`: si las reglas guardadas no se pueden evaluar, se devuelven igual las reglas con `photo_count_error`.

**Decimoquinto lote (2026-12-10, 86 herramientas):** `combine_mask`, portado a partir de una muestra real del usuario con tres componentes combinados en una corrección. La operación no tiene campo propio: se codifica por componente en `MaskBlendMode` -- `0` = sumar, `1` + `MaskValue=0` = restar, `1` + `MaskInverted=true` = intersectar (la muestra traía `MaskBlendMode=1` y `MaskValue=0` en el segundo componente). La fuente se clona con `MaskID`/`MaskSyncID` nuevos dentro de la corrección base y su corrección original queda intacta. Validado en vivo sobre una copia virtual de la foto del usuario: el componente nuevo se guardó y el guard lo verificó; la copia se eliminó después.

**Decimosexto lote (2026-12-10, 88 herramientas):** `set_mask_curves` y `edit_mask_point_colors`, portadas a partir de dos muestras dibujadas a mano por el usuario. La curva local se guarda como pares de STRINGS (`MainCurve = { "0,0", "95,130", "255,255" }`, y `RedCurve`/`GreenCurve`/`BlueCurve` por canal); el point color es `CorrectionRangeMask = { Type = 1, PointModels = { "x y r g b t" }, SampleType, Version, ColorAmount, Invert }`. Ambas escriben por `GuardedMaskWrite`. Validado en vivo sobre una copia virtual: curva escrita y verificada (`0,0 / 64,80 / 255,255`) y edición de point color (`ColorAmount`, `Invert`, puntos intactos). De paso, el guard dejó de exigir exactamente un `PointModels` para rangos de color: Lightroom permite varios puntos de muestra.

## Auditoría de cobertura de las 16 entradas restantes (2026-12-10)

| Upstream | Nuestro equivalente | Veredicto |
| --- | --- | --- |
| `set_metadata` | `batch_metadata` + `set_location` (+ accesibilidad en lectura) | **Parcial**: faltan campos de escritura (`rights_usage_terms`, `creator_url`, `copyright_info_url`, `alt_text`, `extended_description`); además 16.0.1 rechaza el texto IPTC. |
| `set_rating_and_flag` | `set_rating` + `set_flags` | **Cubierto** (dos llamadas). |
| `remove_photos_from_catalog` | `remove_from_catalog` | **Cubierto**; faltan el dedupe y el rechazo del path compartido entre master y copia. |
| `list_export_presets` | — | **Falta**: exige parsear los archivos de presets de exportación. |
| `get_lens_blur` / `set_lens_blur` | — | **Bloqueado**: el controlador no activa Lens Blur en esta instalación (se probó y se revirtió). |
| `create_develop_snapshot` | `create_snapshot` (`replace` + id devuelto) | **Cubierto**. |
| `apply_auto_adjustments` | `apply_auto` (ya acepta `photo_ids`) | **Cubierto**. |
| `reset_develop_adjustments` | `reset_develop` | **Cubierto** desde este lote: acepta `photo_ids` (hasta 100), con resultados por foto y deadline. Validado en vivo con 2 copias virtuales. |
| `apply_denoise` | `ai_denoise` | **Cubierto** desde este lote: acepta `photo_ids` (hasta 100) con resultados por foto y deadline; validado en vivo con 2 copias virtuales (fallback manual por ser JPEG). |
| `list_spots` | `get_spots` (incluye `RetouchAreas`) | **Cubierto**, con más datos. |
| `create_gradient_mask` | `add_local_adjustment` + `update_gradient_mask` + `combine_mask` | **Cubierto**. |
| `create_brush_mask` | `add_local_adjustment` (`mask_type: brush`) + `add_brush_strokes` | **Cubierto**. |
| `create_range_mask` | `add_range_mask` + `combine_mask` | **Cubierto**. |
| `get_mask` | `list_masks` + `read_local_adjustments` + `get_develop_settings` | **Cubierto** (repartido en tres lecturas). |
| `create_mask` | `add_ai_mask` | **Cubierto**. |

Resumen: 12 cubiertas, 2 parciales y 2 bloqueadas. Lo pendiente de valor real son los campos extra de `set_metadata`.

**Decimoséptimo lote (2026-12-10, 89 herramientas):** `list_export_presets`, el único de la columna "falta" que se podía resolver sin la UI. Nuevo `ExportPresets.lua`: recorre la carpeta de presets exportación del usuario y parsea los `.lrtemplate` como TEXTO (nunca se ejecutan; su formato es Lua tolerante con `ZSTR`), extrayendo título, carpeta, formato, calidad, tamaño, patrón de nombre y destino, y marcando `usable` solo para exportaciones a disco duro. Dos bugs encontrados en vivo: `LrFileUtils.directoryEntries` devuelve un ITERADOR (no una tabla) -- nuestro propio `pruneOldPreviews` también lo asumía mal -- y una herramienta de solo lectura que devuelve vacío sin explicación es indistinguible de "no hay presets", así que ahora devuelve `diagnostics` (raíces probadas, raíz usada, archivos vistos) cuando no lista nada. Validado en vivo: 9 presets reales de esta instalación.

**Revisión cruzada de lo bloqueado (2026-12-11):** se revisaron los otros MCP para ver si resolvieron lo que acá está bloqueado.

- **Creación de spots**: `fadedDexofan/lightroom-agent` sí crea spots Remove/Heal, pero no con una API mágica: agrega una entrada a `RetouchAreas` con los `pm_*` digests CALCULADOS por ellos mismos (`spots/GuardedSpotWrite.lua` son ~36 KB con `ImageFrame`, remapeo y verificación). También documentan qué formato admite qué: Heal en RAW/DNG/JPEG, Remove y generativo solo RAW/DNG. Reimplementar ese cálculo de digests no es un port razonable y queda fuera de alcance; nuestro `delete_spot`/`update_spot` sobre áreas existentes sí funcionan.
- **IPTC de texto y etiqueta de color**: no hay una vía alternativa en el SDK. El upstream (`HandlerMetadata.setMetadata`) y los demás proyectos usan `photo:setRawMetadata`, la misma llamada que en LrC 16.0.1 devuelve `Unknown key` o descarta el valor. No es algo que un plugin pueda sortear.
- **Lens Blur**: resuelto en este proyecto (ver más arriba).

**Decimoctavo lote (2026-12-11, 93 herramientas):** tres de las cuatro mejoras propuestas.

- `rank_by_sharpness`: ordena hasta 20 fotos por nitidez medida (pipeline de `get_photo_stats`) y, con `apply_ratings`, marca 5★ a la mejor y 1★ al resto. La política vive en el servidor; las escrituras pasan por la acción `set_rating` que usaría un agente. Validado en vivo (2 fotos ordenadas).
- `auto_keyword`: deriva keywords de los propios metadatos (fecha, cámara, lente, ciudad/país) con `dry_run`, padre opcional y verificación. En vivo derivó `ILCE-6100`; la fecha se omite cuando el valor raw llega como texto localizado y el plan lo informa en `skipped`.
- `export_photos` acepta `preset_name`/`preset_folder`: el preset aporta formato, calidad, límite de tamaño, espacio de color, subcarpeta y manejo de colisiones (su "ask" se convierte en rename para no abrir un modal); los argumentos explícitos mandan. Validado en vivo exportando con el preset Instagram (subcarpeta del preset + JPEG 6000x4000).
- `compare_with_snapshot`: **no implementable**. `getDevelopSnapshots()` solo expone `snapshotID`, `name` e `id_global`: los ajustes de una instantánea no se pueden leer sin aplicarla. Comparar requeriría aplicarla a la foto del usuario y revertir con undo, o crear y borrar una copia virtual: ambos riesgosos, así que se descarta con motivo.

**Decimonoveno lote (2026-12-11):** `create_snapshot` acepta `photo_ids` (hasta 500): un checkpoint por foto antes de un lote, con resultado por foto. Validado en vivo sobre copias de dos masters distintos (2 creados). Medido de paso: las instantáneas se guardan por ARCHIVO MASTER y las copias virtuales las comparten, así que dos copias de la misma foto colisionan por nombre (la herramienta lo reporta por foto, no finge éxito). La skill `photo-edit-loop` suma la guía del flujo de lote completo (culling → checkpoint → editar una → propagar → verificar → exportar → revertir) con el patrón `remaining_ids`.

**Vigésimo lote (2026-12-12, 94 herramientas):** `cull_photos`, una pasada de culling que evita el costo que tenía hacerlo con tres herramientas: **un solo render por foto** alimenta el ranking de nitidez, el dHash para agrupar duplicados/ráfagas y (con `preview_top`) las previews del top adjuntas. Para eso `get_photo_stats` ahora devuelve también `capture_time` (lectura de catálogo barata en la misma llamada). El agrupador de similitud se extrajo de `find_duplicate_groups` a `groupSamples`, usado por ambas. Solo lectura: no escribe nada. Validado en vivo sobre dos fotos reales: ranking con `capture_time`, grupos vacíos entre escenas distintas y dos imágenes adjuntas con `preview_top=2`.

**Culling sin render (2026-12-13):** `cull_photos` acepta `source: "embedded"`: lee el JPEG que la cámara embebió en el RAW en vez de pedirle un render a Lightroom. Medido por foto: leer 25 MB 29 ms, extraer el JPEG 87 ms, decodificar 1920x1080 550 ms, estadísticas 119 ms, hash 51 ms (~0,85 s en total, contra ~26 s por render). Muestra la foto tal como se tomó, sin ediciones: es lo correcto para elegir finalistas y no para juzgar una edición. La extracción escanea marcadores JPEG y elige el mayor candidato con cabecera SOF válida (los datos del sensor contienen falsos FFD8...FFD9), y una sola decodificación alimenta estadísticas y hash.

**Medición de tamaño de render (2026-12-13):** `get_photo_stats` y `cull_photos` aceptan `size` (64-2048, default 512). Medido sobre 3 RAW ARW de Bariloche 24: a 240 px y a 512 px tardó igual (~60 s por foto, 124 s para 2 de 3). Conclusión honesta: para RAW sin previews estándar, el tamaño no evita el render desde el sensor; el parámetro sirve cuando Lightroom ya tiene cacheado un preview igual o mayor. La solución sigue siendo construir las vistas previas estándar en Lightroom.

**Fallback de preview por export (2026-12-16):** cuando el pipeline de thumbnails se niega a renderizar una foto (`error loading thumb` por caché de preview obsoleta tras un cambio de revelado), `get_photo_preview` ahora exporta la foto una vez (`LrExportSession` con `doExportOnNewTask`, en su propia tarea) y usa ese render. Además deja de esperar el timeout completo cuando solo llegaron errores. La ruta de export queda cubierta por specs con mocks; en vivo no se pudo ejercitar porque tras reiniciar Lightroom los thumbnails volvieron a responder.

**No hacer:** un `git merge` del upstream. Las arquitecturas divergieron (nuestros handlers `HandlerAI`, `HandlerAIMasks`, `HandlerCatalog` no existen allí con esos nombres) y nuestras herramientas propias no tienen contrapartida. Cada port es una adaptación, no una copia.

## Estrategia de specs

- Nuestro runner autoritativo es `scripts/run_lua_specs.py` (Lua 5.5 vía lupa): hoy **578 specs, 0 fallos** (sin cambios: cull es TS). El upstream usa `busted` con ~52 ficheros, por lo que sus specs **no se copian tal cual**: distinto harness y distintos nombres de módulo.
- Regla por port: un `plugin/spec/*_spec.lua` nuevo con mocks locales + un contrato en `server/src/tool-contracts.ts` + su test en `server/src/*.test.ts`. Sin excepción.
- Los guards de regresión existentes se extienden, no se reemplazan: `HandlerOrganization_spec.lua` ya lee el fuente y falla si se revierte alguno de los tres `LrTasks.pcall`; cualquier port que toque esos handlers debe conservarlo.
- Specs del upstream a usar como **referencia de comportamiento**, no como código: `GuardedMaskWrite_spec.lua`, `HandlerRemoveFromCatalog_spec.lua`, `HandlerPreview_spec.lua` (estadísticas), `HandlerVirtualCopies_spec.lua` (fallos de selección), `HandlerAiMetadata_spec.lua`.
- Gate de release: `python scripts/run_lua_specs.py`, `npx tsc --noEmit`, `npx tsc -p tsconfig.test.json`, `npx jest`, `npx eslint src tests`, `claude plugin validate .`. Solo después: build del tarball, inspección de los 27 `.lua` y arranque por stdio.
- Validación en vivo: siempre sobre copia virtual o foto de prueba, nunca `reset_develop scope=all` sobre las fotos de Arocena. El catálogo quedó en 138 fotos tras la validación del fix de `remove_from_catalog`.

## Fuentes

- [Adobe for Claude](https://helpx.adobe.com/creative-cloud/apps/integration-with-other-apps/adobe-connectors/adobe-for-claude.html) y [Adobe for creativity](https://developer.adobe.com/adobe-for-creativity/)
- [Connector Adobe en Claude](https://claude.com/marketplace/connectors/adobe-creativity) — URL, 109 herramientas
- [Adobe MAX 2026](https://news.adobe.com/news/2026/11/adobe-transforms-creative-cloud-tools) — MCP local, beta early 2027
- [Release notes de Lightroom Classic](https://helpx.adobe.com/lightroom-classic/help/whats-new/release-notes.html) y [fixed issues](https://helpx.adobe.com/lightroom-classic/desktop/troubleshooting/fixed-issues.html)
- [Lightroom API](https://developer.adobe.com/lightroom/lightroom-api-docs/api)
- [Upstream Automaat/lightroom-mcp](https://github.com/Automaat/lightroom-mcp) — README, `RELEASE_NOTES.md`, `server/src/tool-contracts.ts`, `plugin/spec/`
- [PHLEARN: Claude con Photoshop y Lightroom](https://phlearn.com/magazine/how-to-use-claude-with-photoshop) — confirmación en escenario de MAX de que Lightroom queda fuera del MCP local
