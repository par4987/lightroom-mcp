# 01 — Exposición y tono

## Leer el histograma
El histograma cuenta píxeles por nivel de luminancia (0 negro, 255 blanco).
- Picos pegados a ambos extremos: la escena excede el rango dinámico; decide qué extremo sacrificas (o usa máscaras o HDR).
- Todo comprimido en el centro, sin tocar extremos: escena plana o con niebla. Es un problema de contraste, no de exposición.
- Hueco a la derecha: subexposición… o una escena oscura por naturaleza (noche, low-key). Distínguelo mirando la imagen.
- Hueco a la izquierda: sobreexposición o clave alta. Sin clipping, es recuperable.

`photo-metrics` entrega `histogram_32bins_pct` (32 contenedores de 8 niveles) y `p1/p5/p50/p95/p99`. Mira p5 y p95/p99 antes que la media: la media de un paisaje con un 15 % de cielo quemado y un 70 % de bosque oscuro puede salir "normal". Para eso existe la pista `dynamic_range_exceeded`.

## Qué es recuperable
| Estado | Renderizado (JPEG/PNG/TIFF) | RAW |
|---|---|---|
| R, G y B a 255 (`clipped_all_channels_pct`) | Nada. Bajar Exposure o Highlights da gris plano | Puede ser solo el render: prueba `Exposure2012` −1 y `Highlights2012` −100. Si el sensor saturó los tres canales, tampoco hay dato |
| Un canal a 255, los otros no | Saturación de color: HSL del canal o `Whites2012` negativo | Lightroom reconstruye desde los canales no saturados; suele volver algo de textura |
| 240–254 | `Highlights2012` −30 a −60 devuelve detalle | igual, con más margen |
| Negros 0–5 (`crushed_black_pct`) | sin detalle; si es low-key, déjalo | hay más datos de los que se ven, con ruido |
| 6–20 | `Shadows2012` positivo | igual |

En captura, protege las altas luces: lo quemado no existe en ningún sitio y las sombras se recuperan pagando ruido. Exponer a la derecha sin quemar (ETTR) maximiza la señal. El histograma y los avisos de la cámara se calculan sobre su JPEG interno, así que en RAW suelen avisar antes de que el sensor sature.

## Los seis sliders de tono
- `Exposure2012` (−5…+5 EV): desplaza todo; +1 EV ≈ doble de luz lineal. Corrige primero el error de captura y refina después.
- `Contrast2012` (−100…+100): en positivo separa los medios tonos (más pendiente en el centro) y empuja sombras y luces hacia los extremos. Por encima de +40 tiende a quemar lo que acabas de salvar; una curva S suave es más controlable.
- `Highlights2012`: mitad superior. −30 a −60 es el rango típico de rescate; más allá de −80 las luces se agrisan.
- `Shadows2012`: mitad inferior. +20 a +40 abre sombras; desde +60 aparecen ruido y halos en bordes de alto contraste.
- `Whites2012`: coloca el punto blanco. Sin píxeles cerca de 255, +10 a +25 da brillo sin quemar. Con quemado real, en negativo solo agrisa el blanco.
- `Blacks2012`: coloca el punto negro. −15 a −30 asienta los negros; con niebla funciona mejor que subir Contrast.

Orden de juicio: Exposure (error global) → Whites/Blacks (extremos) → Highlights/Shadows (rescate) → Contrast o curva (carácter). Lightroom procesa en orden fijo; este orden sirve para decidir bien, no para el motor. En Lightroom, mantener Alt/Option al arrastrar Whites o Blacks muestra dónde empieza el recorte; con la API, vuelve a medir un JPEG exportado.

## Curva tonal
`set_tone_curve` acepta `channel` (main, red, green, blue) y puntos `[x, y]` 0–255 con x estrictamente creciente; los extremos (0,0) y (255,255) se añaden solos. Presets: `linear`, `medium_contrast`, `strong_contrast`.
- S suave estándar: `[[64, 52], [192, 206]]`; sustituye a un exceso de Clarity con menos halos.
- Curva main para contraste global; R/G/B para color por tono (bajar el azul en altas luces quita un tinte frío de los brillos).
- Levantar el punto negro (p. ej. `(0, 12)`) crea un fade deliberado; no lo hagas sin intención.
- No apiles Contrast alto, Clarity alto y curva S fuerte: triplican el efecto y generan halos.

## Casos típicos (valores de partida; afina con el preview)
**Subexpuesta** (`underexposed`: mean < 55 y p95 < 150): `Exposure2012` +0.9 a +1.4 · `Shadows2012` +20 a +30 · `Blacks2012` −10 a −18. Con ISO alto, decide la reducción de ruido junto con esta subida (04): el ruido que hoy no se ve aparecerá. En RAW con ruido fuerte, aplica Denoise antes de juzgar lo demás.

**Sobreexpuesta con quemado** (`clipped_all_channels_pct` > 1 %): `Exposure2012` −0.4 a −0.8 · `Highlights2012` −50 a −70 · `Whites2012` −15 a −25. En renderizados, di qué zona es pérdida asumida y ofrece alternativas.

**Rango dinámico excedido** (cielo quemado y suelo oscuro): no hay un ajuste global que arregle ambos. Suelo: `Shadows2012` +30 a +45 o máscara lineal inferior con `exposure` +0.4 a +0.8 y `shadows` +20. Cielo: si está a 255 en un renderizado, máscara `sky` solo para darle tono (maquillaje), o solución en origen.

**Plana o con neblina** (`low_contrast_flat`): Exposure sin cambios (±0.1) · `Whites2012` +15 a +25 · `Blacks2012` −20 a −30 · `Contrast2012` +10 a +20 · `Dehaze` +10 a +20 · `Clarity2012` +5 a +12. El remedio son los extremos y la presencia.

**Clave alta intencional** (mean > 190 sin clipping): no corrijas la exposición. `Whites2012` +5 a +10, `Blacks2012` −5, `Clarity2012` +5; confirma que el clipping sigue en ~0.

**Clave baja intencional** (fondo negro, motivo bien expuesto): no subas Exposure global; protege el motivo con una máscara si hace falta.

## Evita
- Subir `Exposure2012` más de +1.5 sin mirar el preview.
- `Highlights2012` por debajo de −90 o `Shadows2012` por encima de +70: el resultado delata la edición.
- Juzgar la exposición solo por la media cuando hay cielo.
