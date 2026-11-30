<p align="center"><img src="Assets/logo.png" width="160" alt="Logo de DMReport"></p>

# DMReport

**DMReport** es una app de Mac para DITs y asistentes de cámara: elige el disco del rodaje (o cualquier carpeta con clips) y genera **reportes de clips por día de rodaje** y un **master report** de toda la producción, en PDF, HTML y CSV.

Lee lo que ya existe en tus discos (clips, ALE, WAV de sonido, reportes de copia de [Bitmatch](https://github.com/BitmatchApp/Bitmatch) y camera reports en PDF) y lo junta en un solo documento listo para producción y postproducción.

> La app **solo lee** tu material. Nunca modifica, mueve ni borra clips ni sonido. Lo único que escribe son los reportes que exportas y los proxies, en la carpeta que elijas fuera del material.

## Qué hace

- **Días de rodaje.** Reconoce carpetas como `D08_20261126` (día 8, 26 nov 2026), `DIA 3`, `Day_12`… Agrega el disco completo y crea un día por carpeta.
- **Rollos de cámara.** Cualquier carpeta con video es un rollo, esté suelta en el día o dentro de `01_CAMERA`, `CAM`, `VIDEO`… Soporta estructuras de tarjeta como la de Sony (`M4ROOT/CLIP`) e ignora proxies, miniaturas y carpetas `ascmhl`.
- **Datos de cada clip.** Duración, timecode de inicio–fin, resolución, FPS, códec, bitrate, audio y cámara, con 1 o 3 miniaturas por clip.
  - **ALE (ARRI y otros).** Si el rollo tiene un `.ale`, se usan sus datos: TC, ISO, balance de blancos, shutter, lente, look y escena/toma.
  - **XML de Sony y Canon.** Se usan para identificar la cámara.
  - **MXF, MKV y AVI.** Se leen con ffmpeg/ffprobe; esto incluye el ProRes 4444 de ARRI.
- **Escena y toma.** Se asignan solas a cada clip:
  - **Por timecode con el sonido.** Si cámara y sonido están sincronizados, cada clip toma la escena y la toma del WAV que se solapa con él.
  - **Por orden del camera report de ZoeLog.** Los clips sin sonido (broll, MOS) se emparejan alineando la lista de clips con la de tomas. De ZoeLog también salen el lente, los filtros y el stop.
  - **A mano.** Puedes corregirlas en la tabla del rollo; lo escrito a mano no se sobrescribe. Si un clip se asignó por orden y no coincide el número de tomas, aparece marcado para revisar.
- **LUT para las miniaturas.** En los datos del reporte puedes elegir un LUT `.cube` (por ejemplo, el de la serie) o una conversión automática de LogC3 y S-Log3 a Rec.709, para todos los clips o solo para los que están en Log. Se aplica al ver y al exportar, sin volver a analizar.
- **Sonido.** Lee los metadatos BWF/iXML de los WAV (Sound Devices, Zoom, Zaxcom…): escena, toma, tape, circled, timecode, nombres de pista y notas del grabador.
- **Verificación de copias.** Lee los reportes `BitMatch_Report_*.json` y muestra, para cada rollo y cada disco de destino, si la copia quedó verificada. El DIT puede escribir una confirmación manual en un rollo, por ejemplo una re-verificación contra el MHL.
- **PDFs anexados.** Los PDF de la carpeta del día (por ejemplo el camera report de ZoeLog) y los PDF propios de las carpetas `Reports` (por ejemplo una nota aclaratoria) se agregan al final de ese día en el PDF.
- **Proxies.** Genera proxies con el LUT del proyecto, el recorte al aspecto que elijas y el sonido sincronizado por timecode. Puede generarlos solos al terminar cada copia verificada de Bitmatch (ver [Proxies](#proxies)).
- **Notas.** Puedes agregar datos del reporte (producción, cliente, empresa, operador), notas por día, por rollo y por clip, y la cámara, el rollo y el lugar.
- **Guardado automático.** Todo lo que escribes se guarda solo y vuelve al abrir la app. También puedes guardar y abrir proyectos (`.reportevideo`).

## Cómo se usa

1. **Agrega el disco del rodaje** con el botón **+** o arrastrándolo a la barra lateral. Si tiene carpetas de días (`D01_…`, `D02_…`), se agrega un día por carpeta. También puedes agregar días sueltos o cualquier carpeta con clips.
2. **Completa los datos del reporte**: título, producción, cliente, empresa y operador.
3. Pulsa **Analizar**. La app lee los clips, el sonido, los reportes de copia y los PDF de cada día.
4. **Revisa cada día y cada rollo.** Puedes agregar notas, la cámara, el rollo y el lugar, una nota por clip, quitar o agregar PDFs anexados y escribir una confirmación manual de la copia.
5. Usa **Exportar** para guardar el reporte.

Arriba de la barra lateral se ven el reporte en el que estás trabajando y el disco o carpeta de origen, con su ruta y si está conectado. Los días se agrupan por disco. Si un disco no está conectado, sus días quedan marcados y no se pueden volver a analizar hasta conectarlo; lo ya analizado se puede seguir viendo y exportando.

## Proxies

En la barra lateral, **Proxies** tiene las opciones y la cola.

1. **Elige la carpeta de destino.** Se crea una carpeta por día y por rollo, igual que en el disco del material: `Proxies/D08_20261126/A014APFV/A014C001….mov`. Para que sea rápido, usa un SSD distinto del disco del material; la app no deja elegir una carpeta dentro de los días.
2. **Elige el formato:**
   - **Códec:** ProRes 422 Proxy (recomendado para editar), LT, 422, H.264 o HEVC (para enviar por internet). Se codifica con el hardware de la Mac.
   - **Tamaño:** 1920×1080, 1800×1080 (1.66), 1998×1080 (1.85), 1920×804 (2.39), 1280×720, vertical o uno personalizado.
   - **Encuadre:** *Recortar al aspecto* llena el cuadro recortando al centro (por ejemplo, Open Gate de la Alexa Mini LF, 4480×3096, a 1.66 queda en 4480×2688 y luego 1800×1080). *Cuadro completo* muestra todo con barras negras.
   - **LUT:** el de **Datos del reporte**, respetando "solo clips en Log", o en todos los clips.
   - **Sonido:** el WAV que se solapa con el clip por timecode (el mismo que asigna escena y toma, con prioridad al sonido directo sobre el ambiente). Si un clip no tiene, lleva el audio de cámara.
   - **Nombre:** igual al clip (el montaje los reconecta directo con el original) o con la escena y la toma.
3. **Genera** desde el panel, el menú **Proxies** de la barra de herramientas, o con clic derecho en un día o un rollo. Los días sin analizar se analizan antes.

Los proxies conservan el timecode del clip. Un proxy a medias nunca queda con el nombre final: si se cancela o falla, se borra. Con **No rehacer los proxies que ya existen**, volver a generar solo hace los que faltan.

### Desde una tarjeta o carpeta, sin agregarla al reporte

En **Proxies → Desde una tarjeta o carpeta**, arrastra la tarjeta de la cámara (o cualquier carpeta) o usa **Elegir carpeta y generar…**. También está en el menú **Proxies** de la barra de herramientas.

- La app solo lee los datos de los clips, sin miniaturas, así que empieza a generar en segundos. No se agrega nada al reporte.
- **Sonido:** elige la carpeta o tarjeta del grabador y cada clip lleva su WAV por timecode. Si no eliges una, usa el sonido que haya dentro de la carpeta; si no hay, el audio de cámara.
- Usa el mismo destino, formato, LUT y nombre que el resto de los proxies. Queda `Proxies/<tarjeta>/<rollo>/clip.mov`; si eliges directamente la carpeta del rollo, `Proxies/<rollo>/clip.mov`.
- Un disco con días (`D01_…`, `D02_…`) se separa por día, con el sonido de cada uno.

Leer directo de la tarjeta evita esperar la copia al disco y el cuello de botella del HDD: la tarjeta y un SSD de destino son mucho más rápidos.

### Proxies durante el offload

Activa **Generar proxies al terminar cada copia de Bitmatch**. Mientras la app está abierta, cada 15 segundos revisa los discos del reporte:

- Cuando aparece un reporte de Bitmatch nuevo y **verificado** en un día, analiza ese día y genera los proxies de los rollos copiados. Una copia con errores no genera proxies y queda avisada.
- Las carpetas de días nuevas (por ejemplo `D09_…`) se agregan solas al reporte.
- Solo cuentan las copias nuevas desde que lo activas.

Así, mientras Bitmatch copia la tarjeta siguiente, la app ya está haciendo los proxies de la anterior. Lo más rápido es que Bitmatch copie a la vez a un SSD de trabajo (donde se agrega el disco al reporte) y al disco de respaldo.

## Exportar

**Exportar → Exportar todo** guarda en la carpeta que elijas:

| Archivo | Contenido |
|---|---|
| `<Título> - Master.pdf` | Portada con totales e índice de días, y luego cada día con sus PDFs anexados |
| `Días/<Título> - Día N.pdf` | Un PDF por día |
| `<Título>.html` | Todo el reporte en un solo archivo con las miniaturas incluidas |
| `<Título> - Clips.csv` | Una fila por clip (se abre en Excel o Numbers) |
| `<Título> - Sonido.csv` | Una fila por archivo de sonido |

Los PDF son A4 y nunca parten un clip ni una fila entre dos páginas.

## Requisitos

- macOS 14 o posterior.
- Xcode 16 o posterior (Swift 6) para compilar.
- Opcional, pero recomendado: [ffmpeg](https://ffmpeg.org) para leer MXF, MKV y AVI y sacar sus miniaturas:

  ```bash
  brew install ffmpeg
  ```

  Sin ffmpeg, la app funciona con MOV, MP4 y M4V.

## Instalar

```bash
git clone https://github.com/felipeviuu/DMReport.git
cd DMReport
./build-app.sh
open dist/DMReport.app
```

`build-app.sh` compila la app y crea `dist/DMReport.app`, que puedes copiar a Aplicaciones. Si macOS no deja abrirla la primera vez, haz clic derecho en la app → **Abrir**.

## Limitaciones conocidas

- La escena y la toma por sonido necesitan que el timecode de cámara y el de sonido estén sincronizados. Si una cámara no lo está, solo se puede usar el orden de ZoeLog o escribirlas a mano.
- BRAW y R3D aparecen en la lista, pero sin miniaturas ni datos técnicos, y no se generan sus proxies.
- Los proxies necesitan ffmpeg. Leer ProRes 4444 desde un disco duro (HDD) limita la velocidad a más o menos tiempo real; desde un SSD va varias veces más rápido.
- La conversión automática a Rec.709 es aproximada y solo reconoce LogC3 y S-Log3; para otras curvas, o para ver el look exacto, usa un LUT `.cube`.

## Licencia

[MIT](LICENSE)
