# 04 — Ruido y enfoque

## El ruido es un problema de señal
El ruido visible depende sobre todo de cuánta luz llegó al sensor. El ISO alto no lo crea: amplifica señal y ruido juntos. Por eso una foto a ISO 6400 y además subexpuesta es el peor caso: al subir exposición o sombras se amplifica también el ruido que hoy queda escondido en la oscuridad. La cadena que conviene explicar: poca luz → ISO alto → poca señal → subexposición → levantar sombras → grano y manchas de color visibles.

| ISO (sensor moderno) | Ruido esperado | Tratamiento |
|---|---|---|
| 100–400 | inapreciable | ninguno |
| 400–1600 | ligero, en sombras | manual suave (`LuminanceSmoothing` 5–20) |
| 1600–3200 | visible en medios tonos | manual 20–40; en RAW valora Denoise |
| 3200–6400 o más | denso, con componente de color | RAW: Denoise; renderizado: manual 35–55 y color 30–45 |
La subexposición baja una fila más: un ISO 6400 subexpuesto 1 EV se comporta como un ISO 12800 bien expuesto. Confirma siempre con la medición o mirando al 100 %.

## Qué mide photo-metrics
- `luminance_noise_sigma`: sigma a resolución completa en teselas, con el filtro de Immerkær (una diferencia de laplacianos que casi ignora la estructura de la imagen) y la mediana de su valor absoluto (robusta frente a bordes), solo en medios tonos (luma 40–210), porque cerca del negro o del blanco el ruido queda recortado.
- `shadow_noise_sigma`: lo mismo en sombras (luma 8–40). Suele quedarse corto frente a lo que se verá al aclarar (la codificación gamma y la cuantización lo comprimen): úsalo como aviso.
- `chroma_noise_sigma` y `chroma_to_luma_ratio`: componente de color (B − R normalizado). Ratio > 1.5 → prioriza `ColorNoiseReduction`.
- `null` cuando no hay suficientes píxeles en la banda (típico en fotos muy oscuras): dilo y no lo estimes.

| sigma (0–255, a 1:1) | Lectura |
|---|---|
| < 2 | limpio |
| 2–5 | grano fino, visible al 100 % |
| 5–10 | visible a 50–100 % |
| > 10 | fuerte: enmascara el detalle fino |
En textura muy fina (arena, follaje) puede sobreestimar; en JPEG con reducción de ruido de cámara subestima y el ruido aparece como manchas.

## Dos tipos de ruido
- Luminancia (grano gris): `LuminanceSmoothing` (0–100), `LuminanceNoiseReductionDetail` (0–100; más alto conserva textura y deja grano) y `LuminanceNoiseReductionContrast` (0–100).
- Color (manchas moradas o verdes): `ColorNoiseReduction` (0–100; 25–45 suele bastar), `ColorNoiseReductionDetail`, `ColorNoiseReductionSmoothness` (manchas grandes).
Partida ISO 3200 en interior sin Denoise: `LuminanceSmoothing` 32, `LuminanceNoiseReductionDetail` 50, `LuminanceNoiseReductionContrast` 20, `ColorNoiseReduction` 35, `ColorNoiseReductionSmoothness` 50.

## Denoise con IA en Lightroom Classic
- Solo RAW: Bayer, X-Trans y varios formatos lineales (DNG lineal, ProRAW, sRAW…). No funciona con JPEG, PNG, TIFF ni PSD: ahí, reducción manual.
- Desde Lightroom Classic 14.4 está en el panel Detalle (casilla y cantidad), es no destructivo y no crea DNG; los sliders clásicos quedan como reducción manual. En versiones anteriores, Photo > Enhance creaba un DNG aparte.
- Aplícalo antes de máscaras IA y de Remove (Adobe lo recomienda porque cambia su resultado) y antes de juzgar sombras y nitidez. Solo se aplica una vez por foto; en lote corre en segundo plano y usa mucha GPU.
- Con `ai_denoise` del MCP: comprueba el `method` que devuelve (nativo o `manual_fallback`) y dile al usuario cuál se aplicó. Si la herramienta está pensada para el flujo antiguo y falla, indica el paso manual (Detalle → Denoise).
- Tras Denoise, re-evalúa la nitidez al 100 %.

## Nitidez
Claves: `Sharpness` (0–150), `SharpenRadius` (0.5–3), `SharpenDetail` (0–100), `SharpenEdgeMasking` (0–100).
| Parámetro | Qué hace | Partida |
|---|---|---|
| `Sharpness` | intensidad | 40 general · 25–30 ISO alto · 55–60 ISO bajo y buena óptica |
| `SharpenRadius` | anchura del borde | 1.0 general · 0.8 detalle fino · 1.3–1.5 bordes suaves |
| `SharpenDetail` | textura fina | 25–30 piel · 40–50 general · 55–70 arquitectura |
| `SharpenEdgeMasking` | limita la nitidez a bordes | 10–20 retrato limpio · 25–40 general · 60–80 con ruido |
Enmascara en proporción al ruido: sigma > 5 → masking ≥ 60; sigma < 2 → 20–30. El orden de los sliders no altera el render, pero juzga la nitidez después de decidir la reducción de ruido y mirando al 100 %: si no, subirás nitidez que solo realza grano.

## Desenfoque: qué tipo es
- Movimiento (velocidad lenta para la focal, estela direccional): la nitidez no lo arregla; acéptalo o conviértelo en expresivo.
- Foco desplazado (nítido en otro plano): no recuperable con sliders.
- Falta de acutancia (difracción a f/16 o más, óptica blanda): `Sharpness` y `SharpenDetail` con masking moderado.
- Bajo contraste en el motivo: `Texture` y `Clarity2012` locales ayudan más que Sharpening.
`mean_edge_energy` solo compara fotos del mismo sensor y tamaño; con sigma alto, el ruido la infla (el script lo avisa).

## Evita
- `LuminanceSmoothing` por encima de 60: piel de plástico.
- Salvar en color un ISO altísimo con una cara como motivo: valora el B&N (el grano monocromo es textura; el cromático, defecto).
- Proponer Denoise con IA para JPEG o PNG.
