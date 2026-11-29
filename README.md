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

- La escena y la toma de los camera reports de ZoeLog todavía no se asignan a cada clip. El PDF se anexa tal cual.
- BRAW y R3D aparecen en la lista, pero sin miniaturas ni datos técnicos.
- Las miniaturas de material en Log (LogC, S-Log…) se ven planas porque no se aplica LUT.

## Licencia

[MIT](LICENSE)
