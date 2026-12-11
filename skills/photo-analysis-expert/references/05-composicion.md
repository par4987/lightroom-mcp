# 05 — Composición

## El recorte forma parte del diagnóstico
Antes de proponer un recorte mira la imagen y, si está en Lightroom, lee `CropTop/CropLeft/CropBottom/CropRight/CropAngle` con `get_develop_settings`: un recorte ya aplicado cambia lo que se puede proponer.

## Peso visual (de más a menos)
1. Caras y ojos. 2. Contraste local alto. 3. Color saturado (rojos y amarillos). 4. Líneas convergentes. 5. Texto y símbolos.
Prueba rápida: tapa mentalmente el motivo. ¿Adónde va el ojo? Si va a una esquina vacía o a algo que compite (rama, cartel, farola), recórtalo o bájalo con una máscara local.

## Reglas útiles y cuándo romperlas
- Tercios: punto de partida, no criterio de calidad.
- Centrado y simetría: arquitectura, reflejos, un motivo fuerte o un retrato frontal con mirada a cámara.
- Aire hacia donde mira o se mueve el motivo; al revés, la mirada choca con el borde.
- Líneas guía hacia el motivo; si salen del encuadre, el recorte está mal.
- Horizonte nivelado salvo intención clara. En horizontes largos (mar, lago) alrededor de 1° ya se percibe: nivela con precisión (`CropAngle` o Upright en modo nivel) y comprueba con la cuadrícula. Verticales convergentes: `PerspectiveUpright` o `PerspectiveVertical`.
- Si la inclinación parece intencional (dinamismo) y es ambiguo, pregunta.

## Proponer un recorte
1. Formato de salida primero: 1:1 retrato formal y redes; 3:2 reportaje; 16:9 paisaje cinematográfico; 4:5 vertical editorial.
2. Qué sobra: bordes sin aporte y elementos discordantes.
3. Dónde va el motivo según la regla elegida.
4. En retrato, no cortes por articulaciones (muñecas, codos, rodillas, cuello).
5. Si el recorte deja pocos píxeles para el uso previsto, dilo; recortar más del ~40 % del área rara vez compensa.
Claves: `CropTop/CropLeft/CropBottom/CropRight` (0–1, fracción del lado) y `CropAngle` (grados, ±45); se dan juntas en `set_develop_settings`. En Lightroom Classic 15.5 o posterior se puede bajar la opacidad del área recortada para ver lo que queda fuera.

## Transformación
`PerspectiveVertical` y `PerspectiveHorizontal` (−100…+100), `PerspectiveRotate` (±10°), `PerspectiveAspect` (−100…+100), `PerspectiveScale` (50–150), `PerspectiveX`/`PerspectiveY` (desplazamiento), `PerspectiveUpright` (modo: Off, Auto, Level, Vertical, Full, Guided). Corrige antes la distorsión de lente (`LensProfileEnable` = 1 o `LensManualDistortionAmount`).

## Profundidad y capas
Una foto fuerte de paisaje o calle suele tener primer plano (ancla y escala), plano medio (motivo) y fondo (contexto). Con solo dos, se ve plana. En edición, separa planos con máscaras: por ejemplo, baja un poco la exposición o la claridad del primer plano con un degradado lineal.

## Composición y luz juntas
Si el motivo está bien colocado pero la luz está en el fondo, el ojo se va al fondo: el remedio es de máscara (02), no de recorte.

## Viñeta
`PostCropVignetteAmount` (−100…+100) con `PostCropVignetteMidpoint`, `Roundness`, `Feather` y `Style`. Suave (−15 a −25, midpoint 50, feather 70) dirige la mirada sin notarse; por debajo de −40 es un efecto evidente. No la uses para esconder un borde sucio: recórtalo.
