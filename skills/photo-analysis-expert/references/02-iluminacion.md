# 02 — Iluminación

## Principio
En revelado no se añade luz: se redistribuye la que hay. El trabajo es reconstruir la jerarquía luminosa que el ojo percibió y la cámara aplanó. Antes de tocar nada: ¿de dónde venía la luz, qué quería iluminar el fotógrafo y qué falló?

## Leer la dirección y la calidad de la luz
Las métricas de píxel no ven la dirección de la luz; aquí manda la inspección visual (`get_photo_preview` o la imagen).

| Pista | Lectura |
|---|---|
| Sombras cortas bajo el motivo, suelo muy iluminado | luz cenital (mediodía) |
| Media cara iluminada y media en sombra | luz lateral |
| Borde brillante alrededor del motivo, cara en sombra | contraluz |
| Reflejo en los ojos (catchlight) | posición de la fuente; su forma delata el modificador |
| La luz cae rápido con la distancia (el fondo se hunde enseguida) | fuente pequeña y cercana: lámpara, flash |
| Sombras de borde nítido | fuente dura (sol directo, flash desnudo) |
| Transiciones graduales | fuente suave (nublado, ventana, softbox) |

## Razón de contraste
Diferencia en EV entre la zona más iluminada y la más oscura con detalle.

| Razón | Tipo | Estrategia |
|---|---|---|
| < 2 EV | plana | Whites/Blacks, curva, Dehaze moderado |
| 2–4 EV | normal | corrección estándar |
| 4–7 EV | alto contraste | decidir qué extremo sacrificar; máscaras |
| > 7 EV (contraluz, interior con ventana) | excedida | máscaras locales; en origen, HDR |

Ventana o cielo que se come la escena: `add_ai_mask` con `selection_type=sky` o `background` y `exposure` −0.7 a −1.2, `highlights` −25 en esa zona. Si esa zona ya está a 255 en un renderizado, la máscara solo la agrisa (01).

## Tipos de fuente
- Dura (sol, flash desnudo): `Highlights2012` −45, `Shadows2012` +18, `Clarity2012` +8. Un reflejo especular quemado en la piel no se recupera: en origen, difusor.
- Suave (nublado, ventana): `Clarity2012` +12 a +20, `Texture` +8, curva S media. Aquí el contraste es recurso creativo.
- Lateral: ya hay volumen; `Shadows2012` no más de +15 para no aplanarlo.
- Tungsteno o interior cálido: primero WB (03). Si la escena es íntima, deja el resultado algo más cálido que el neutro (≈ +150 a +300 K sobre el neutro en RAW, o +5 a +10 en la escala relativa); el neutro absoluto en interior se ve frío.
- Contraluz: si la silueta es intencional, refuérzala (`Blacks2012` −20, `Clarity2012` +15). Si se quería detalle en el motivo: `add_ai_mask` subject con `exposure` +0.8 y `shadows` +30; si el borde deja halo, ajusta Feather y Edge de la máscara (Lightroom Classic 15.5+) o refina con un radial.

## Flash
- Directo frontal: sombra dura detrás y caída rápida; compensa el fondo con un ajuste lineal o radial.
- Rebotado: luz ya suave; suele faltar contraste (Clarity, curva).
- Relleno en exterior: dos exposiciones en una; no iguales fondo y motivo o pierdes profundidad.

## Máscaras por luz
1. Motivo con luz distinta del fondo: `subject` o `people` con exposición local. Resolverlo con el slider global es el error común.
2. Cielo o pared brillante: `sky` o `background` con `exposure` −0.7 y `highlights` −25.
3. Luz en bandas (persianas, árboles): radial o lineal sobre la banda.
4. Objeto concreto: `objects` con descripción; refina con `add_local_adjustment`.

## Jerarquía en tres capas
Motivo (lo más brillante con detalle o de más contraste local) → entorno inmediato (medio tono) → fondo (el más oscuro en luz baja, el más claro en clave alta). Si las tres capas tienen el mismo brillo, la foto no tiene profundidad; suele verse un único pico central ancho en el histograma (confírmalo mirando). Se separa con máscaras, no con Exposure global.

## Evita
- `Dehaze` por encima de +25 en caras y Clarity alto en paisajes con cielo (halo en el horizonte).
- Igualar motivo y fondo salvo que busques un look plano publicitario.
- Prometer que la edición cambiará la dirección de la luz: si era frontal y plana, recomiéndalo en origen.
