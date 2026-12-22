# PhoneBox Seguro

Versión propia de [PhoneBox](https://github.com/ersinkoc/phonebox) (licencia MIT, © Ersin KOÇ), basada en el commit
auditado `546f282` (v0.10.1, 30 de noviembre de 2026). Convierte una tablet o un teléfono Android viejo en un panel
para tu computadora, igual que el original, pero corrige los riesgos que encontramos en la auditoría.

La rama de trabajo es `seguro`. El original sigue disponible como el remoto `upstream`.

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

1. **Firmar el agente** con un certificado de firma de código de una autoridad reconocida por Windows. Un certificado
   autofirmado no sirve. La firma gratuita de SignPath Foundation no está disponible para esta versión: sus
   [condiciones](https://signpath.org/terms) solo permiten firmar un fork si el proyecto original publica versiones
   firmadas, y PhoneBox todavía no lo hace.
2. **Ejecutar el agente en otra computadora** sin Smart App Control (Linux, macOS o Windows sin esa protección). La
   tablet mostrará los datos de esa máquina.

Por la misma razón, las pruebas del agente se corren en un contenedor Linux de Docker (con Docker Desktop abierto):

```powershell
.\scripts\seguro\test-docker.ps1
```

## Instalar la app en la tablet

1. En la tablet: **Ajustes › Acerca de › Número de compilación** (toca 7 veces), luego **Opciones de desarrollador ›
   Depuración USB**.
2. Conéctala al PC con un cable de datos y acepta el aviso **solo para tu PC**.
3. Ejecuta `.\scripts\seguro\build.ps1 -InstalarApp`.

Si la tablet tiene otros usos (cuentas personales, banco), es mejor emparejarla por Wi-Fi y desactivar la depuración
USB después: la depuración USB le da a la computadora control total de la tablet.

Si la cámara de la tablet no abre el QR de emparejamiento (`phonebox://pair`), conéctala por USB una vez con el Wi-Fi
del agente activado: el emparejamiento por Wi-Fi se configura solo.

## Uso seguro

- Abre los ajustes desde el icono de la bandeja. Si escribes `127.0.0.1:8765` a mano, la página te pedirá la clave
  de `%APPDATA%\PhoneBox\local-key.txt`.
- Activa el Wi-Fi del agente solo en tu red de casa.
- Si activas las aprobaciones de Claude Code desde la tablet, pon bloqueo de pantalla en la tablet.
- En una tablet con Android 9 o anterior sin actualizaciones, úsala solo como panel.

## Traer cambios del original

No hay actualizaciones automáticas. Para incorporar mejoras del original, revísalas antes:

```powershell
git fetch upstream
git log --oneline seguro..upstream/main
git diff seguro...upstream/main -- agent android
```

Si todo está bien, `git merge upstream/main`, resuelve los conflictos en los archivos marcados con «PhoneBox
Seguro», corre las pruebas y vuelve a compilar.

## Desinstalar

- Tablet: desinstala la app y desactiva la depuración USB (y «Revocar autorizaciones de depuración USB»).
- PC: `.\scripts\uninstall.ps1 -Purge` borra el agente, sus ajustes y el registro.
