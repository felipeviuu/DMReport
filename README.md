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

## Compilar

```bash
git clone https://github.com/felipeviuu/DMReport.git
cd DMReport
./build-app.sh
open dist/DMReport.app
```

`build-app.sh` compila en modo release y crea `dist/DMReport.app` (con su ícono) y `dist/DMReport.zip` para compartir.

## Firma y notarización

El script firma con el mejor certificado que encuentre en el llavero:

| Certificado | Resultado |
|---|---|
| **Developer ID Application** | Firma para distribuir. Si existe el perfil de notarización, la app también se notariza y se puede abrir en cualquier Mac sin advertencias |
| **Apple Development** | Funciona en tus Macs, pero en otros Macs macOS la bloquea |
| Ninguno | Firma ad hoc; en otros Macs hay que abrirla con clic derecho → Abrir |

Para distribuirla firmada y notarizada (requiere el Apple Developer Program):

1. En Xcode → Settings → Accounts → tu equipo → **Manage Certificates…** → **+** → **Developer ID Application**.
2. Crea una contraseña de app en [account.apple.com](https://account.apple.com) (Inicio de sesión y seguridad → Contraseñas de apps) y guárdala una vez en el llavero:

   ```bash
   xcrun notarytool store-credentials DMReport --apple-id <tu Apple ID> --team-id <TEAMID>
   ```

3. Vuelve a correr `./build-app.sh`: firma con Developer ID, notariza y engrapa el ticket (`stapler`).

El logo se genera con código (`Scripts/make-icon.swift`); para cambiarlo, edita el script y corre `swift Scripts/make-icon.swift Assets`.

## Estructura del código

| Archivo | Qué hace |
|---|---|
| `Views.swift` | Interfaz SwiftUI: barra lateral de días/rollos/sonido, formularios y tablas |
| `AppModel.swift` | Estado de la app, análisis, exportación y guardado automático |
| `Models.swift` | Datos: proyecto, día, rollo, clip, sonido y verificación |
| `DayScanner.swift` | Detecta días, rollos, sonido, PDFs y reportes de Bitmatch; lee ALE |
| `ClipAnalyzer.swift` | Metadatos y miniaturas de clips (AVFoundation y ffmpeg/ffprobe) |
| `SoundAnalyzer.swift` | Lector de WAV/BWF (chunks `fmt`, `bext`, `iXML`) |
| `ReportBuilder.swift` | Genera el HTML del reporte y los CSV |
| `PDFExporter.swift` | Convierte el HTML en PDF A4 paginado y anexa PDFs |
| `Scripts/make-icon.swift` | Dibuja el logo y genera `Assets/AppIcon.icns` |

## Limitaciones conocidas

- La escena y la toma de los camera reports de ZoeLog todavía no se asignan a cada clip. El PDF se anexa tal cual.
- BRAW y R3D aparecen en la lista, pero sin miniaturas ni datos técnicos.
- Las miniaturas de material en Log (LogC, S-Log…) se ven planas porque no se aplica LUT.

## Licencia

[MIT](LICENSE)
