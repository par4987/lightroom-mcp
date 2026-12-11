# 07 — Recetas por género

Puntos de partida que ahorran las primeras iteraciones; no sustituyen al preview. Los Kelvin valen para RAW; en archivos renderizados usa la escala relativa (03).

## Retrato
Prioridad: la piel.
```
WB: según la fuente (RAW con luz de día ≈ 5200–5600 K)
Exposure2012 +0.1 a +0.3 (o según medición) · Contrast2012 +8 · Highlights2012 −18 · Shadows2012 +14 · Blacks2012 −12
Clarity2012 −4 (nunca alto en primeros planos) · Texture 0 (+6 si la piel viene demasiado lisa) · Vibrance +8
SaturationAdjustmentOrange −10 · LuminanceAdjustmentOrange +8
Sharpness 35 · SharpenRadius 1.0 · SharpenDetail 25 · SharpenEdgeMasking 20
Máscara people: exposure +0.2, shadows +12, saturation −6
Radial pequeño en ojos (feather 80): sharpness +30, clarity +8
Viñeta: PostCropVignetteAmount −15, midpoint 60, feather 80
```
Dehaze positivo marca manchas de piel: máximo +8.

## Paisaje
Prioridad: profundidad y tres planos.
```
WB: Daylight (≈ 5500 K) con sol; Cloudy (≈ 6500 K) calienta una escena nublada o en sombra
Contrast2012 +12 · Highlights2012 −38 · Shadows2012 +22 · Whites2012 +10 · Blacks2012 −18
Clarity2012 +12 · Dehaze +8 · Texture +10 · Vibrance +14
SaturationAdjustmentBlue +14 · LuminanceAdjustmentBlue −8 · HueAdjustmentGreen +6
Sharpness 55 · SharpenRadius 1.0 · SharpenDetail 50 · SharpenEdgeMasking 40
Máscara sky: exposure −0.6, highlights −20, saturation +12, clarity +8
Degradado lineal inferior (primer plano): exposure −0.2, clarity +8
```
Horizonte nivelado. Si hay agua con reflejo, trátala con su propia máscara (lineal o landscape).

## Calle
Prioridad: un motivo claro en una escena caótica.
```
Contrast2012 +14 · Highlights2012 −22 · Shadows2012 +16 · Blacks2012 −20
Clarity2012 +10 · Texture +12 · Vibrance +6 · Saturation −4 si la escena es muy colorida
```
En B&N: `ConvertToGrayscale` y mezcla `GrayMixerRed` +20 (carteles, ladrillo), `GrayMixerBlue` −25 (cielo, cristales).

## Arquitectura
Prioridad: líneas rectas y textura de material.
```
LensProfileEnable 1 (o LensManualDistortionAmount) antes de la perspectiva
PerspectiveUpright (Auto, Vertical o Guided) o PerspectiveVertical/Horizontal
Contrast2012 +16 · Highlights2012 −30 · Shadows2012 +20 · Whites2012 +6 · Blacks2012 −16
Clarity2012 +18 · Texture +14
Sharpness 60 · SharpenDetail 55 · SharpenEdgeMasking 45
```

## Producto
Prioridad: producto nítido, color fiel y fondo controlado.
```
WB: exacto a la fuente (pregunta el Kelvin de los focos; en RAW, cuentagotas sobre una carta gris)
Exposure2012: que el producto no recorte
Contrast2012 +6 · Highlights2012 −8 (solo con brillo especular) · Shadows2012 0
Whites2012 +12 · Blacks2012 −8 · Clarity2012 +6 · Texture +10 · Vibrance +4
Sharpness 65 · SharpenRadius 0.8 · SharpenDetail 60 · SharpenEdgeMasking 30
```
Fondo: si el destino exige blanco puro (algunos marketplaces lo piden en la imagen principal), el fondo debe llegar a 255 y el producto no; hazlo con una máscara `background` (exposure/whites), no subiendo todo. Si no lo exige, un fondo 245–252 conserva la sombra de apoyo. Verifica midiendo el JPEG exportado.

## Noche y baja luz
Prioridad: ruido y fuentes de luz.
```
RAW: Denoise primero (panel Detalle), sobre todo con ISO ≥ 3200. Renderizado: reducción manual
WB: no neutralices farolas ni neones; corrige solo si la dominante tapa la escena
Exposure2012 +0.3 a +0.7 · Highlights2012 −25 · Shadows2012 +24 · Blacks2012 −14
Clarity2012 +6 · Dehaze +10 (humedad) · Vibrance +4 · SaturationAdjustmentOrange −6
Sin Denoise: LuminanceSmoothing 30–45 · ColorNoiseReduction 30–40
Sharpness 30 · SharpenDetail 35 · SharpenEdgeMasking 60
```
ISO ≥ 6400 con una persona como motivo: valora el B&N; el grano cromático en la piel es el peor defecto nocturno.

## Blanco y negro
Prioridad: la mezcla por canales.
```
ConvertToGrayscale true (perfil monocromo de Adobe; Camera Monochrome no admite mezcla)
GrayMixerRed +18 · GrayMixerOrange +8 · GrayMixerYellow +4 · GrayMixerGreen −10 · GrayMixerAqua −10 · GrayMixerBlue −30
Contrast2012 +16 · Clarity2012 +14 (el B&N tolera más claridad) · Blacks2012 −14 · Whites2012 +10
Curva: preset strong_contrast o puntos [64, 44], [192, 216]
Grano: GrainAmount 18 · GrainSize 25 · GrainFrequency 30
```
Corrige el WB antes de convertir: la mezcla parte del color original.

## Qué evitar por género
| Género | Evita |
|---|---|
| Retrato | Clarity alto, Dehaze > +8, SharpenDetail > 40 en piel |
| Paisaje | Dehaze > +25 (halos), SaturationAdjustmentBlue > +30 |
| Calle | Saturation global > +15 |
| Arquitectura | perspectiva antes de corregir la distorsión |
| Producto | clipping en el producto; fondo casi blanco cuando el destino exige 255 |
| Noche | LuminanceSmoothing > 60; Denoise con IA en JPEG (no existe) |
| B&N | dejar la mezcla GrayMixer a 0; esperar que HSL o Saturation cambien la mezcla |
