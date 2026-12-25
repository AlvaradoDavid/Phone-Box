# PhoneBox Seguro

Versión propia de [PhoneBox](https://github.com/ersinkoc/phonebox) (licencia MIT, © Ersin KOÇ), basada en el commit
auditado `546f282` (v0.10.1, 30 de noviembre de 2026). Convierte una tablet o un teléfono Android viejo en un panel
para tu computadora, igual que el original, pero corrige los riesgos que encontramos en la auditoría.

La rama de trabajo es `seguro`. El original se puede añadir como el remoto `upstream` para comparar o traer cambios.

**¿Tienes Windows 11 con Smart App Control?** Ve directo a [Usarlo con Docker](#usarlo-con-docker). La historia del
proyecto, las decisiones y lo que falta por probar están en [docs/seguro/PROYECTO.md](docs/seguro/PROYECTO.md).

## Qué cambia frente al original

| Riesgo en el original | Qué hace PhoneBox Seguro |
|---|---|
| Se actualiza solo cada 6 horas desde GitHub: reemplaza el agente y mete el APK en la tablet por adb **sin preguntar** | El agente **nunca** consulta ni descarga versiones. Para actualizar, compilas tú desde el código. «Instalar la app del teléfono» usa solo el `PhoneBox.apk` que compilaste |
| Lee tu token de Claude Code (`~/.claude/.credentials.json`) cada 3 minutos, sin interruptor | Apagado por defecto. Se activa en Ajustes › AI quotas › «Leer mi sesión de Claude Code». Apagado, el archivo no se abre |
| La API local `127.0.0.1:8765` no tiene contraseña: cualquier programa del PC puede cambiar ajustes, emparejar un teléfono o crear un widget que ejecuta PowerShell | Pide una **clave local**. El navegador la recibe como cookie `HttpOnly` y `SameSite=Strict` al abrir los ajustes desde la bandeja. Los scripts la envían en la cabecera `X-PhoneBox-Key`. Solo los hooks de Claude Code, Codex y Cursor quedan abiertos |
| Aprobar permisos de Claude Code desde el teléfono venía activado (bastaba instalar el hook) | Apagado por defecto: quien tenga la tablet en la mano podría autorizar comandos en tu PC |
| La app Android incluye el «puente» (lee notificaciones, contactos, portapapeles y arranca al encender) | Eliminado, con sus permisos. En el PC solo funcionaba con macOS |
| El QR de emparejamiento pasaba por una página de `ersinkoc.github.io`, y el QR de descarga apuntaba al APK oficial | El QR abre la app directo (`phonebox://pair`). No hay QR de descarga: se instala tu propio APK |
| El instalador oficial usa `irm … \| iex` y quita la marca de descarga a los archivos (`Unblock-File`) | Compilas desde el código con `scripts\seguro\build.ps1`. El APK se firma con **tu** clave |

Lo demás (widgets, plantillas, editor, conexión por USB y Wi-Fi con TLS anclado) es igual al original.

## Compilar

Necesitas el SDK de .NET 10, el SDK de Android (viene con Android Studio) y un JDK 17 o 21.

```powershell
.\scripts\seguro\build.ps1
```

El resultado queda en `dist\seguro\agent` (el agente, con `PhoneBox.apk` al lado) y `dist\seguro\SHA256SUMS.txt`.

La primera vez se crea tu clave de firma del APK en `%USERPROFILE%\.phonebox-seguro\firma`. **Guárdala**: Android solo
acepta actualizaciones de la app firmadas con la misma clave.

## Smart App Control

Si Windows tiene **Smart App Control** activado, no deja ejecutar el agente compilado. Tampoco deja ejecutar el
agente oficial, porque ninguno está firmado por una autoridad reconocida. No lo desactives. Las salidas son:

1. **Usar el agente en WSL o en Docker**, en este mismo PC. Es gratis y es lo que explica la sección siguiente.
2. **Firmar el agente** con un certificado de firma de código de una autoridad reconocida por Windows. Un certificado
   autofirmado no sirve. La firma gratuita de SignPath Foundation no está disponible para esta versión: sus
   [condiciones](https://signpath.org/terms) solo permiten firmar un fork si el proyecto original publica versiones
   firmadas, y PhoneBox todavía no lo hace.
3. **Ejecutar el agente en otra computadora** sin Smart App Control (Linux, macOS o Windows sin esa protección). La
   tablet mostrará los datos de esa máquina.

Por la misma razón, las pruebas del agente se corren en un contenedor Linux de Docker (con Docker Desktop abierto):

```powershell
.\scripts\seguro\test-docker.ps1
```

## Usarlo con WSL o con Docker

El agente corre en Linux, aislado de Windows, y un script de PowerShell le envía lo que solo se ve desde Windows. La
tablet se conecta por Wi-Fi. Hay dos modos, y `phonebox.ps1` los maneja igual:

| Modo | Cuándo |
|---|---|
| **WSL** (recomendado) | Uso diario. Docker Desktop puede estar cerrado, lo que libera unos 750 MB. Docker solo hace falta una vez, para prepararlo |
| **Docker** | Alternativa, o si no quieres crear una distribución de WSL. Algo más aislado: tiene su propia red |

| Funciona | No funciona en este modo |
|---|---|
| Reloj, clima, pronóstico, calendarios, notas, temporizadores, noticias, webhooks, Home Assistant | Controlar la música, volumen, atajos, teclas, trackpad y micrófono |
| CPU, RAM, GPU NVIDIA, discos y red de Windows; temperatura de la CPU en portátiles ASUS | Procesos, ping, Discord, OBS y Steam local |
| Letra sincronizada de lo que suena en Spotify | Otros reproductores; carátulas |
| Sesiones de Claude Code: trabajando, te espera, terminada | Aprobar permisos desde la tablet; cuotas; sesiones de Codex |
| Página de ajustes y editor de páginas | Conexión de la tablet por USB |

**Qué datos se mueven.** La letra se pide a [lrclib.net](https://lrclib.net), que recibe el título, el artista, el álbum y la
duración de cada canción; se apaga en las opciones del widget de letras. De las sesiones de Claude Code solo salen hacia la
tablet el nombre, la carpeta, el estado y las horas, por tu red y cifrados: nunca la conversación. Los nombres se ocultan en
Ajustes › Claude Code.

### La primera vez

1. Comprueba que tu red de casa esté marcada como **privada** (Configuración › Red e Internet › Propiedades de la
   conexión). El script se niega a abrir el puerto en una red pública.
2. Abre el puerto para la tablet. Necesita PowerShell **como administrador** y crea una sola regla: TCP 8766, solo en
   redes privadas y solo para tu misma red.

   ```powershell
   .\scripts\seguro\abrir-puerto.ps1
   ```

3. Para el modo WSL, prepáralo una sola vez con Docker Desktop abierto. Copia también los ajustes y el emparejamiento que
   ya tuvieras en Docker. Sáltate este paso si prefieres quedarte en Docker.

   ```powershell
   .\scripts\seguro\phonebox.ps1 preparar-wsl
   ```

4. Arranca. Usa WSL si está preparado; si no, Docker, que la primera vez construye la imagen y tarda unos minutos. Al
   terminar abre los ajustes.

   ```powershell
   .\scripts\seguro\phonebox.ps1 iniciar
   ```

5. Instala la app en la tablet ([más abajo](#instalar-la-app-en-la-tablet)).
6. En los ajustes, **General › Emparejar un teléfono por Wi-Fi**, y escanea el QR. Si la cámara no lo abre, conecta la
   tablet por USB y ejecuta `phonebox.ps1 emparejar`. Acepta solo si el código coincide.

### Cada día

```powershell
.\scripts\seguro\phonebox.ps1 iniciar     # con -Modo docker o -Modo wsl eliges tú
.\scripts\seguro\phonebox.ps1 ajustes     # abre la página de ajustes
.\scripts\seguro\phonebox.ps1 estado      # agente, datos y tablet
.\scripts\seguro\phonebox.ps1 detener
.\scripts\seguro\phonebox.ps1 autoinicio  # opcional: al entrar en Windows (-Quitar lo desactiva)
```

Si pasas el PC del cable al Wi-Fi (o al revés), en WSL no hay que hacer nada; en Docker, vuelve a ejecutar `iniciar`. La
tablet guarda las dos direcciones y se reconecta sola. Windows trata cada conexión como una red distinta, así que marca las dos como privadas. Si el router le
da a tu PC una dirección nueva, activa la búsqueda automática en el diálogo de Wi-Fi de la tablet o vuelve a emparejarla.
Después de cambiar el código, usa `iniciar -Reconstruir`; en WSL compila con el SDK de .NET 10, sin Docker.

Probado en una Galaxy Tab A 2016 (SM-T280, Android 5.1.1, WebView 95). En Android anterior a 7.1.1 la tablet no puede
consultar el clima directamente, así que en este modo se lo pide al agente.

### Qué puede hacer el agente en WSL

- Corre con el usuario `app`, sin privilegios y sin poder obtenerlos. No ve el disco `C:` ni puede abrir programas de
  Windows, y las carpetas que WSL comparte entre distribuciones (con conexiones hacia Docker y Windows) están vacías para él.
- Sus dos puertos solo existen en `127.0.0.1`. A la tablet la lleva un puente (`puente.ps1`) que escucha en el 8766 de tu red
  local, solo si Windows la tiene como privada, y pasa los datos cifrados sin poder leerlos.
- Comparte la red interna de WSL con las demás distribuciones: es la única diferencia de aislamiento con Docker.
- Los ajustes y las claves están dentro de la distribución `phonebox-seguro`, en `/datos`. Cada modo tiene los suyos: lo que
  cambies en uno no pasa al otro.

### Qué puede hacer el contenedor de Docker

- La página de ajustes se publica solo en `127.0.0.1` y sigue pidiendo la clave local. El puerto de la tablet (8766) se
  publica solo en la dirección de tu red local, cifrado y con la clave del emparejamiento.
- Corre sin usuario administrador, sin privilegios, con el sistema de archivos en solo lectura y en una red de Docker
  propia. No ve tus archivos de Windows ni tu sesión de Claude Code.
- Los ajustes y las claves están en el volumen `phonebox-seguro-datos`. Para borrarlo todo: `phonebox.ps1 detener` y
  `docker volume rm phonebox-seguro-datos`.

## Instalar la app en la tablet

1. En la tablet: **Ajustes › Acerca de › Número de compilación** (toca 7 veces), luego **Opciones de desarrollador ›
   Depuración USB**.
2. Conéctala al PC con un cable de datos y acepta el aviso **solo para tu PC**.
3. Ejecuta `.\scripts\seguro\build.ps1 -InstalarApp`, que compila e instala. Si ya compilaste el APK, basta con
   `.\scripts\seguro\phonebox.ps1 instalar-app`.

Si la tablet tiene otros usos (cuentas personales, banco), es mejor emparejarla por Wi-Fi y desactivar la depuración
USB después: la depuración USB le da a la computadora control total de la tablet.

Si la cámara de la tablet no abre el QR de emparejamiento (`phonebox://pair`), conéctala por USB una vez con el Wi-Fi
del agente activado: el emparejamiento por Wi-Fi se configura solo. Con el agente en WSL o Docker, usa `phonebox.ps1 emparejar`.

## Dedicar la tablet solo a PhoneBox

- **Pantalla de inicio:** en los ajustes, activa «Usa el panel como pantalla de inicio del teléfono» y elige PhoneBox
  cuando la tablet pregunte. Así el panel se abre al encenderla. Si tiene patrón o PIN, aparece después de desbloquearla.
- **Tablet lenta:** con el cable USB conectado, este script quita las animaciones y detiene las apps que el panel no
  usa. No borra ni desinstala nada. Está pensado para la SM-T280 con Android 5.1; en ella bajó la memoria en uso de 578 a
  483 MB. Algunas apps vuelven al reiniciar, así que hay que repetirlo.

  ```powershell
  .\scripts\seguro\tablet.ps1 optimizar   # restaurar: devuelve las animaciones; estado: solo mira
  ```

- **Corriente:** el panel mantiene la pantalla encendida y el puerto USB de un PC puede no bastar para cargarla. Usa un
  cargador de pared.

## Uso seguro

- Abre los ajustes desde el icono de la bandeja; con WSL o Docker, con `phonebox.ps1 ajustes`. Si escribes `127.0.0.1:8765` a
  mano, la página te pedirá la clave de `%APPDATA%\PhoneBox\local-key.txt` (con WSL o Docker, está dentro de la distribución o del contenedor).
- Activa el Wi-Fi del agente solo en tu red de casa.
- Si activas las aprobaciones de Claude Code desde la tablet, pon bloqueo de pantalla en la tablet.
- En una tablet con Android 9 o anterior sin actualizaciones, úsala solo como panel.

## Traer cambios del original

No hay actualizaciones automáticas. Para incorporar mejoras del original, revísalas antes:

```powershell
git remote add upstream https://github.com/ersinkoc/phonebox.git   # solo la primera vez
git fetch upstream
git log --oneline seguro..upstream/main
git diff seguro...upstream/main -- agent android
```

Si todo está bien, `git merge upstream/main`, resuelve los conflictos en los archivos marcados con «PhoneBox
Seguro», corre las pruebas y vuelve a compilar.

## Desinstalar

- Tablet: desinstala la app y desactiva la depuración USB (y «Revocar autorizaciones de depuración USB»).
- PC, con WSL o Docker (el último paso, en PowerShell como administrador). Borra también los ajustes y el emparejamiento:

  ```powershell
  .\scripts\seguro\phonebox.ps1 autoinicio -Quitar
  .\scripts\seguro\phonebox.ps1 detener
  wsl --unregister phonebox-seguro
  docker volume rm phonebox-seguro-datos
  docker rmi phonebox-seguro
  .\scripts\seguro\abrir-puerto.ps1 -Quitar
  ```

- PC, con el agente nativo: `.\scripts\uninstall.ps1 -Purge` borra el agente, sus ajustes y el registro.
