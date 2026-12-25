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

La primera vez se crea tu clave de firma del APK en `%APPDATA%\PhoneBoxSeguro\firma`. **Guárdala**: Android solo
acepta actualizaciones de la app firmadas con la misma clave.

## Smart App Control

Si Windows tiene **Smart App Control** activado, no deja ejecutar el agente compilado. Tampoco deja ejecutar el
agente oficial, porque ninguno está firmado por una autoridad reconocida. No lo desactives. Las salidas son:

1. **Usar el agente en Docker**, en este mismo PC. Es gratis y es lo que explica la sección siguiente.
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

## Usarlo con Docker

El agente corre en un contenedor Linux y un script de PowerShell le envía la CPU, la RAM, la GPU NVIDIA, los discos y la
red de Windows. La tablet se conecta por Wi-Fi.

| Funciona | No funciona en este modo |
|---|---|
| Reloj, clima, pronóstico, calendarios, notas, temporizadores, noticias, webhooks, Home Assistant | Música, volumen, atajos, teclas, trackpad y micrófono |
| CPU, RAM, GPU NVIDIA, discos y red de Windows | Temperatura de la CPU, procesos, ping, Discord, OBS y Steam local |
| Página de ajustes y editor de páginas | Conexión de la tablet por USB; sesiones y cuotas de Claude Code o Codex |

### La primera vez

1. Comprueba que tu red de casa esté marcada como **privada** (Configuración › Red e Internet › Propiedades de la
   conexión). El script se niega a abrir el puerto en una red pública.
2. Abre el puerto para la tablet. Necesita PowerShell **como administrador** y crea una sola regla: TCP 8766, solo en
   redes privadas y solo para tu misma red.

   ```powershell
   .\scripts\seguro\docker\abrir-puerto.ps1
   ```

3. Arranca. La primera vez construye la imagen y tarda unos minutos; al terminar abre los ajustes.

   ```powershell
   .\scripts\seguro\docker\phonebox.ps1 iniciar
   ```

4. Instala la app en la tablet ([más abajo](#instalar-la-app-en-la-tablet)).
5. En los ajustes, **General › Emparejar un teléfono por Wi-Fi**, y escanea el QR. Si la cámara no lo abre, conecta la
   tablet por USB y ejecuta `phonebox.ps1 emparejar`. Acepta solo si el código coincide.

### Cada día

```powershell
.\scripts\seguro\docker\phonebox.ps1 iniciar     # arranca también Docker Desktop si está cerrado
.\scripts\seguro\docker\phonebox.ps1 ajustes     # abre la página de ajustes
.\scripts\seguro\docker\phonebox.ps1 estado      # agente, datos y tablet
.\scripts\seguro\docker\phonebox.ps1 detener
.\scripts\seguro\docker\phonebox.ps1 autoinicio  # opcional: al entrar en Windows (-Quitar lo desactiva)
```

Si pasas el PC del cable al Wi-Fi (o al revés), vuelve a ejecutar `iniciar`: la tablet guarda las dos direcciones y se
reconecta sola. Windows trata cada conexión como una red distinta, así que marca las dos como privadas. Si el router le
da a tu PC una dirección nueva, activa la búsqueda automática en el diálogo de Wi-Fi de la tablet o vuelve a emparejarla.
Después de cambiar el código, usa `iniciar -Reconstruir`.

Probado en una Galaxy Tab A 2016 (SM-T280, Android 5.1.1, WebView 95). En Android anterior a 7.1.1 la tablet no puede
consultar el clima directamente, así que en este modo se lo pide al agente.

### Qué puede hacer el contenedor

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
   `.\scripts\seguro\docker\phonebox.ps1 instalar-app`.

Si la tablet tiene otros usos (cuentas personales, banco), es mejor emparejarla por Wi-Fi y desactivar la depuración
USB después: la depuración USB le da a la computadora control total de la tablet.

Si la cámara de la tablet no abre el QR de emparejamiento (`phonebox://pair`), conéctala por USB una vez con el Wi-Fi
del agente activado: el emparejamiento por Wi-Fi se configura solo. Con el agente en Docker, usa `phonebox.ps1 emparejar`.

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

- Abre los ajustes desde el icono de la bandeja; con Docker, con `phonebox.ps1 ajustes`. Si escribes `127.0.0.1:8765` a
  mano, la página te pedirá la clave de `%APPDATA%\PhoneBox\local-key.txt` (con Docker, está dentro del contenedor).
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
- PC, con Docker (el último paso, en PowerShell como administrador):

  ```powershell
  .\scripts\seguro\docker\phonebox.ps1 autoinicio -Quitar
  .\scripts\seguro\docker\phonebox.ps1 detener
  docker volume rm phonebox-seguro-datos
  docker rmi phonebox-seguro
  .\scripts\seguro\docker\abrir-puerto.ps1 -Quitar
  ```

- PC, con el agente nativo: `.\scripts\uninstall.ps1 -Purge` borra el agente, sus ajustes y el registro.
