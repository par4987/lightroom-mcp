# 03 — Color y balance de blancos

## Por qué el WB va primero en el juicio
Una dominante falsea cómo juzgas la exposición y el color (un tinte cálido hace parecer más quemadas las luces). Corrígela antes de decidir tono y HSL. Lightroom procesa en orden fijo, así que cambiar el WB después no rompe nada, pero obliga a revisar lo que decidiste mirando colores falsos.

## La física de una dominante (para explicarla bien)
Cada fuente tiene una temperatura de color correlacionada (CCT): una incandescente doméstica ronda 2700 K (menos si está atenuada), una halógena 2800–3000 K, la luz de día 5000–6500 K. Una fuente de CCT baja emite poco en azul y mucho en rojo. El balance de blancos compensa multiplicando los canales; si la cámara asume una luz más fría que la real, o su WB automático conserva a propósito parte del tono cálido (muchas cámaras tienen un modo de prioridad de ambiente), no compensa lo suficiente y todo queda naranja. Con poco azul en la luz, los azules de la escena apenas reflejan nada y quedan apagados incluso tras corregir.

## Dos escalas según el archivo
| | RAW (y DNG lineal) | JPEG / PNG / TIFF / HEIC |
|---|---|---|
| `Temperature` | Kelvin 2000–50000 | relativa −100…+100 (0 = como se tomó) |
| `Tint` | −150…+150 | −100…+100 |
| Presets | As Shot, Auto, Daylight, Cloudy, Shade, Tungsten, Fluorescent, Flash, Custom | solo As Shot, Auto, Custom |
| Qué hace | fija la luz asumida (no destructivo) | corrige sobre un WB ya horneado |

En RAW, el Kelvin del slider es la luz que Lightroom asume: bajarlo enfría la imagen y subirlo la calienta. En la escala relativa, negativo enfría y positivo calienta. Nunca escribas "Temperature = 3200" para un JPEG o PNG: ese valor no existe en su escala. La temperatura es logarítmica en la práctica: 300 K a 3000 K pesan unas tres veces más que 300 K a 5500 K (piensa en mireds, 1 000 000 / K).

### Valores de partida en RAW
| Fuente | CCT aproximada | Punto de partida |
|---|---|---|
| Incandescente doméstica / LED cálido | 2700–3000 K | 2800–3100 K |
| Halógena / foco de estudio tungsteno | 3000–3200 K | 3000–3300 K |
| Fluorescente / LED neutro | 3500–4500 K | 3800–4500 K (+ Tint si hay verde) |
| Sol directo | 5000–5600 K | 5200–5600 K |
| Nublado | 6000–7000 K | 6200–7000 K |
| Sombra abierta | 7000–9000 K | 7000–8000 K |
Los presets de Lightroom fijan valores que dependen del perfil de cámara; tras elegir uno, lee el Kelvin real con `get_develop_settings`.

### Valores de partida en renderizados
No hay equivalencia exacta Kelvin ↔ escala relativa (Adobe la aproxima caso a caso). Parte de la severidad y ajusta mirando:
| `cast_strength` (R/G − B/G) | `Temperature` de partida |
|---|---|
| 0.06–0.15 (leve) | −5 a −12 |
| 0.15–0.35 (moderada) | −12 a −25 |
| > 0.35 (fuerte, tungsteno sin corregir) | −25 a −45 |
Para dominantes frías, los mismos valores en positivo. `Tint`: verde (`green_deviation` > 1.08) → positivo (+5 a +15); magenta (< 0.92) → negativo. Alternativas: `Auto` como punto de partida, o el cuentagotas de WB sobre algo que deba ser neutro (papel, camisa, pared gris), paso manual si tu MCP no lo expone. Con dominante fuerte en un renderizado, avisa de que la corrección será imperfecta: el azul se grabó con poca señal; en RAW sería limpia.

### Explica la cifra
Relaciónala con la física: "la bombilla ronda 2700–3000 K y la cámara equilibró para una luz más fría; en un RAW pondría Temperature ≈ 3000 K. Como es un PNG, la escala es relativa: parto de −35 y ajusto hasta que el marco blanco se vea blanco".

## Cómo mide photo-metrics la dominante
- Referencia: el 5 % de píxeles más brillantes sin canales saturados (los brillos no saturados tienden a reflejar el color de la luz); contraste con el promedio global (gray world).
- `R_G_ratio`, `B_G_ratio`, `cast_strength = R/G − B/G` (+ cálida, − fría), `green_deviation` (tinte).
- `confidence`: `high` con ≥ 500 píxeles de referencia claros y ambos métodos de acuerdo; `low` si discrepan o la referencia es oscura. Con `low`, la escena puede no tener ningún neutro (bosque, atardecer, escenario con focos de color): no corrijas a ciegas.

## Dominante frente a saturación de un canal
- Dominante: todos los canales desplazados en la misma dirección en toda la imagen. Remedio: WB.
- Saturación de canal: un canal recortado en zonas concretas (`channel_at_255` con R alto y G/B ~0). Remedio: HSL de ese color, no WB.
- Error frente a intención: una hora dorada, farolas o un escenario en rojo son la foto. Corrige el error; respeta la intención.

## HSL
Claves `HueAdjustment*`, `SaturationAdjustment*`, `LuminanceAdjustment*` en 8 canales (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta), −100…+100.
- Piel: `SaturationAdjustmentOrange` −8 a −15, `LuminanceAdjustmentOrange` +6 a +10, `HueAdjustmentOrange` −4 a +4. En retrato usa Vibrance, no Saturation global.
- Tras corregir tungsteno: naranjas y amarillos siguen cargados → `SaturationAdjustmentOrange` −10 a −20, `SaturationAdjustmentYellow` −5 a −10. Azul apagado → `SaturationAdjustmentBlue` +10 a +20 y `LuminanceAdjustmentBlue` −5.
- Cielo: `SaturationAdjustmentBlue` +15 a +25 y `LuminanceAdjustmentBlue` −10, o máscara `sky` con `saturation` +18.
- Vegetación amarillenta: `HueAdjustmentGreen` +8 a +12 en vez de saturar.
- Ciudad nocturna: conserva la temperatura; baja `SaturationAdjustmentOrange` si molesta.

## Vibrance y Saturation
Saturation afecta a todo por igual (por encima de +15 en piel se nota); Vibrance intensifica lo poco saturado y protege la piel: es la opción por defecto. Saturation negativo sirve para apagar escenas sobrecargadas.

## Grading creativo (después de corregir)
Color Grading: `SplitToningShadowHue`/`SplitToningShadowSaturation`, `SplitToningHighlightHue`/`SplitToningHighlightSaturation`, `ColorGradeMidtoneHue`/`ColorGradeMidtoneSat`, `ColorGradeShadowLum`/`ColorGradeMidtoneLum`/`ColorGradeHighlightLum`, `ColorGradeGlobalHue`/`Sat`/`Lum`, `SplitToningBalance`, `ColorGradeBlending` (hue 0–360, saturación 0–100).
1. Teal and orange: sombras hue ≈ 200–215 y saturación 10–20; luces hue ≈ 35–50 y saturación 10–20.
2. Frío editorial: WB algo más frío que el neutro (−200 a −400 K en RAW, −5 a −10 relativo), `SaturationAdjustmentOrange` −8, `SaturationAdjustmentGreen` −6.
3. Cálido cinematográfico: WB +150 a +300 K sobre el neutro (+5 a +10 relativo), `SaturationAdjustmentBlue` −10.

## Blanco y negro
Con `ConvertToGrayscale = true`, el panel HSL pasa a ser el mezclador B&N y la mezcla se controla con `GrayMixerRed`, `GrayMixerOrange`, `GrayMixerYellow`, `GrayMixerGreen`, `GrayMixerAqua`, `GrayMixerBlue`, `GrayMixerPurple`, `GrayMixerMagenta` (−100…+100). `LuminanceAdjustment*` y `SaturationAdjustment*` no son la mezcla. Tras convertir, comprueba con `get_develop_settings` qué claves quedaron activas.
- Cielo dramático: `GrayMixerBlue` −30 a −45, `GrayMixerAqua` −15.
- Piel luminosa: `GrayMixerOrange` +10 a +20, `GrayMixerRed` +10.
- Vegetación: `GrayMixerGreen` negativo la oscurece, positivo la aclara.
La mezcla parte del color original: corrige el WB antes de convertir. El perfil Camera Monochrome no admite mezcla; los monocromos de Adobe sí.

## Evita
- `Auto` WB como destino con dominantes fuertes: es punto de partida.
- Saturation global por encima de +15 sin preview a tamaño real.
- Perseguir un WB perfecto sin un neutro de referencia: prioriza la piel y los colores de memoria (césped, cielo, pan).
- Desaturar un atardecer para "corregirlo".
