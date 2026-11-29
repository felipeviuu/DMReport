<p align="center"><img src="Assets/logo.png" width="160" alt="Logo de DMReport"></p>

# DMReport

**DMReport** es una app de Mac para DITs y asistentes de cámara: elige el disco del rodaje (o cualquier carpeta con clips) y genera **reportes de clips por día de rodaje** y un **master report** de toda la producción, en PDF, HTML y CSV.

Lee lo que ya existe en tus discos (clips, ALE, WAV de sonido, reportes de copia de [Bitmatch](https://github.com/BitmatchApp/Bitmatch) y camera reports en PDF) y lo junta en un solo documento listo para producción y postproducción.

> La app **solo lee** tus discos. Nunca modifica, mueve ni borra material.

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
- **Notas.** Puedes agregar datos del reporte (producción, cliente, empresa, operador), notas por día, por rollo y por clip, y la cámara, el rollo y el lugar.
- **Guardado automático.** Todo lo que escribes se guarda solo y vuelve al abrir la app. También puedes guardar y abrir proyectos (`.reportevideo`).

## Cómo se usa

1. **Agrega el disco del rodaje** con el botón **+** o arrastrándolo a la barra lateral. Si tiene carpetas de días (`D01_…`, `D02_…`), se agrega un día por carpeta. También puedes agregar días sueltos o cualquier carpeta con clips.
2. **Completa los datos del reporte**: título, producción, cliente, empresa y operador.
3. Pulsa **Analizar**. La app lee los clips, el sonido, los reportes de copia y los PDF de cada día.
4. **Revisa cada día y cada rollo.** Puedes agregar notas, la cámara, el rollo y el lugar, una nota por clip, quitar o agregar PDFs anexados y escribir una confirmación manual de la copia.
5. Usa **Exportar** para guardar el reporte.

Arriba de la barra lateral se ven el reporte en el que estás trabajando y el disco o carpeta de origen, con su ruta y si está conectado. Los días se agrupan por disco. Si un disco no está conectado, sus días quedan marcados y no se pueden volver a analizar hasta conectarlo; lo ya analizado se puede seguir viendo y exportando.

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
- BRAW y R3D aparecen en la lista, pero sin miniaturas ni datos técnicos.
- La conversión automática a Rec.709 es aproximada y solo reconoce LogC3 y S-Log3; para otras curvas, o para ver el look exacto, usa un LUT `.cube`.

## Licencia

[MIT](LICENSE)
