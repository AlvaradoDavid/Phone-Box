# Memoria del proyecto

Qué se hizo en PhoneBox Seguro, por qué, cómo se comprobó y qué queda pendiente. Para instalarlo y usarlo, ver
[README-SEGURO.md](../../README-SEGURO.md).

**Estado al 25 de diciembre de 2026:** funciona en una Samsung Galaxy Tab A 2016 (SM-T280, Android 5.1.1) conectada por
Wi-Fi a un PC con Windows 11 y Smart App Control activado, con el agente en WSL y sin necesitar Docker Desktop.

## Cronología

| Fecha | Qué se hizo |
|---|---|
| 29 nov 2026 | Auditoría del código del PhoneBox original, v0.10.1 (commit `546f282`). Sin código malicioso, pero con riesgos de diseño y de configuración |
| 6 dic | Versión propia: sin autoactualización, clave en la API local, token de Claude Code solo con permiso, app Android sin el «puente». Aparece el bloqueo de Smart App Control |
| 22 dic | Repositorio propio en GitHub. Búsqueda de formas de ejecutar el agente en Windows |
| 24 dic | Modo Docker: contenedor sin privilegios y script que le envía los datos de Windows. Probado con el emulador de Android |
| 25 dic | Prueba en la tablet real, ajustes para Android 5 y script para dedicar la tablet solo a PhoneBox |
| 25 dic | Modo WSL. Pantalla de inicio nueva: letra de Spotify, temperatura del procesador y sesiones de Claude Code en lugar del clima |

## Cómo funciona

En WSL (en Docker es igual, sin el puente: el contenedor publica el 8766 directamente en la red local):

```mermaid
flowchart LR
  subgraph PC[PC con Windows]
    M[metricas.ps1<br/>rendimiento, temperatura,<br/>Spotify, sesiones de Claude]
    N[Navegador<br/>página de ajustes]
    P[puente.ps1<br/>red local, puerto 8766]
    subgraph D[Distribución de WSL phonebox-seguro]
      A[Agente]
    end
  end
  T[Tablet<br/>app PhoneBox]
  M -- "127.0.0.1:8765 + clave local" --> A
  N -- "127.0.0.1:8765 + cookie" --> A
  T -- "Wi-Fi<br/>TLS anclado + clave del emparejamiento" --> P
  P -- "127.0.0.1:8766<br/>los mismos bytes cifrados" --> A
  A -- "título, artista, álbum y duración" --> O[lrclib.net]
```

- El agente no puede ver Windows, solo una máquina virtual. Por eso los datos salen de un script en Windows y entran por
  `POST /api/host/metrics`, `/media` y `/sessions`, que solo existen en estos dos modos y exigen la clave local.
- Si el script se detiene, a los 15 segundos los widgets dejan de mostrar valor, en vez de quedarse congelados.
- La tablet recibe las direcciones de red del PC (`PHONEBOX_ADVERTISE`), no la interna del contenedor.

## Decisiones

| Decisión | Motivo |
|---|---|
| Partir del commit auditado y no de la última versión | Es el código que se revisó. Las novedades del original se incorporan a mano, después de leerlas |
| Quitar la autoactualización en lugar de apagarla | Una versión oficial reemplazaría esta. En Windows, el original solo comprueba un SHA-256 publicado junto al propio archivo |
| No desactivar Smart App Control | Es la protección de todo el PC, y aquí solo estorba a un programa |
| Docker en lugar de firmar el agente | Gratis e inmediato. A cambio, no controla volumen, música ni atajos de Windows |
| WSL como modo principal, Docker como alternativa | Docker Desktop ocupa unos 750 MB para un agente de unos 130 MB |
| Un puente en PowerShell y no `netsh portproxy` ni la red en espejo | No necesita administrador, no deja cambios permanentes y sigue solo los cambios de red |
| Leer la temperatura con el controlador de ASUS (`ATKACPI`) | Ya viene con el portátil y no pide administrador. La zona térmica de Windows marcaba 28 °C fijos, y otros programas instalan su propio controlador |
| Solo Spotify, no cualquier reproductor | Es lo que se pidió, y evita enviar a LRCLIB los títulos de los videos del navegador |
| Un solo recuadro para las temperaturas del procesador y de la GPU (métrica `temps`) | Se comparan de un vistazo; cada una lleva el color de su recuadro de uso |
| Llamar «terminada» a una sesión sin actividad que ya respondió | «Inactiva» no distinguía la que acabó su trabajo de la que solo se abrió |
| Publicar la página de ajustes solo en `127.0.0.1` | Desde ella se pueden cambiar todos los ajustes y emparejar dispositivos |
| Negarse a arrancar en redes públicas | El puerto de la tablet queda abierto a la red local |
| Mantener el identificador de la app Android | Cambiarlo afecta a la conexión por USB del agente nativo, que no se podía probar |

## Archivos propios

| Archivo | Para qué sirve |
|---|---|
| `agent/PhoneBox.Agent/LocalAuth.cs` | Clave de la API local, enlaces de un solo uso y página de acceso |
| `agent/PhoneBox.Agent/ContainerMode.cs` | Lo que cambia en WSL y en Docker: direcciones, puertos y fuentes públicas por Wi-Fi |
| `agent/PhoneBox.Agent/HostMetrics.cs` | Recibe y valida las métricas de Windows |
| `agent/PhoneBox.Agent/Unix/HostActivity.cs` | Recibe y valida la canción y las sesiones de Claude Code |
| `agent/PhoneBox.Agent/config.default.docker.json` | Configuración inicial en WSL y en Docker |
| `agent/PhoneBox.Agent.Tests/SeguroTests.cs` | Pruebas de todo lo anterior |
| `docker/Dockerfile` | Imagen del agente |
| `scripts/seguro/build.ps1` | Compila el APK, lo firma con tu clave y compila el agente de Windows |
| `scripts/seguro/test-docker.ps1` | Corre las pruebas del agente en Docker |
| `scripts/seguro/phonebox.ps1` | Preparar WSL, iniciar, detener, ajustes, emparejar, instalar la app, estado y autoinicio |
| `scripts/seguro/metricas.ps1` | Envía los datos de Windows al agente |
| `scripts/seguro/puente.ps1` | Lleva a la tablet desde la red local hasta el agente en WSL |
| `scripts/seguro/wsl/` | Configuración de la distribución y arranque aislado del agente |
| `scripts/seguro/abrir-puerto.ps1` | Regla del firewall para la tablet |
| `scripts/seguro/tablet.ps1` | Alivia una tablet antigua dedicada a PhoneBox |

Los cambios en archivos del original están marcados con «PhoneBox Seguro» en un comentario. Para verlos todos:
`git diff 546f282..seguro`.

## Problemas encontrados y cómo se resolvieron

| Problema | Causa | Solución |
|---|---|---|
| Windows no deja abrir el agente (`0x800711C7`) | Smart App Control bloquea programas sin una firma reconocida; al oficial también | Agente en Docker |
| La tablet se empareja, pero no vuelve a conectar | El agente anunciaba la dirección interna del contenedor | `PHONEBOX_ADVERTISE` con las direcciones del PC |
| El agente no arranca con el sistema de archivos en solo lectura | Usaba un bloqueo con nombre, que necesita escribir en disco | En el contenedor se omite: el nombre del contenedor ya impide duplicarlo |
| «Ping» con 100 % de pérdida | La imagen no incluye el programa `ping` | Desactivado en la configuración del contenedor |
| Sin clima en Android 5 | Android anterior a 7.1.1 no confía en el certificado de Open-Meteo | La tablet se lo pide al agente, que solo consulta una lista cerrada de sitios |
| El aviso de WebView desactualizado sale en cada inicio | En Android 5 la última versión es la 95 y el original recomienda la 105 | Al cerrarlo, no vuelve hasta que cambie la versión |
| La tablet no encuentra el PC al pasar del cable al Wi-Fi | Cada conexión tiene su dirección | Se anuncian las dos; hay que volver a ejecutar `iniciar` |
| La tablet no llega al PC | La red estaba marcada como pública y el firewall bloqueaba el puerto | Red privada y `abrir-puerto.ps1` |
| La letra no llegaba en WSL | Al tapar `/mnt` para aislar al agente se tapaba también `/etc/resolv.conf`, que apunta ahí: se quedaba sin DNS | `agente.sh` copia el DNS antes de taparlo |
| `iniciar` tardaba 23 segundos | `Get-NetIPConfiguration` tarda 9 y las consultas del firewall, 5 | .NET y el objeto COM del firewall: 11 segundos |
| Los scripts fallan sin motivo en PowerShell 5.1 | Trata como error lo que un programa escribe en `stderr` | Los programas externos se ejecutan mediante una función que solo mira el código de salida |

## Pruebas

- **Agente:** todas las pruebas correctas en un contenedor Linux (25 de diciembre de 2026). Incluyen las del original y
  las propias de esta versión. Unas pocas del original se ajustaron porque daban por hecho un comportamiento que aquí
  cambia: aprobaciones activadas de fábrica, actualizaciones por red y el enlace de emparejamiento.
- **App Android:** 37 pruebas unitarias. En el emulador (Android 17) y en la tablet real (Android 5.1.1): instalación,
  emparejamiento, panel con datos y clima.
- **Contenedor:** conserva el emparejamiento al reiniciar y al recrearse; sin clave responde 401; por el puerto de la
  tablet no se llega ni a los ajustes ni a las métricas (403); se publica solo en la dirección elegida.

- **WSL:** la tablet real se reconecta sola al cambiar de Docker a WSL. El agente vuelve si se le mata y si se reinicia desde
  los ajustes. Desde la red solo responde el 8766, que niega los ajustes (403); en la dirección interna de WSL no responde
  ninguno. No puede abrir programas de Windows ni ve `C:`.
- **Temperatura:** pasó de 70 a 77 °C con seis procesos cargando el procesador, mientras la GPU bajaba.
- **Interfaz:** 223 pruebas del original (`tools/ui-tests`): panel, letras, sesiones, reloj, idiomas y aspecto, en Edge. Pasan
  221. Las dos que fallan vienen de los cambios del 6 de diciembre en los ajustes: un texto sin traducir y el segundo código QR,
  que aquí se quitó. Una se cambió porque comprobaba el título fijo del widget de letras, y se añadieron las de los estados de
  las sesiones y el recuadro de temperatura.

**Sin probar:**

- Emparejar con el QR y la cámara. En la tablet se hizo por USB, con `phonebox.ps1 emparejar`.
- La reconexión automática al pasar el PC del cable al Wi-Fi, o al revés.
- El agente nativo de Windows en uso real, incluida la conexión de la tablet por USB. Compila, pero no se pudo abrir.
- El resto de las pruebas de interfaz del original (`tools/ui-tests`).
- WSL tras suspender el PC, y la memoria total con Docker Desktop cerrado.

## Límites y pendientes

- Crear la distribución de WSL necesita Docker una vez. Los cambios de código ya no: se compilan con el SDK de .NET.
- **No ejecutes `wsl --shutdown` con Docker abierto:** detiene también todos sus contenedores. Para parar solo el agente,
  `phonebox.ps1 detener`.
- La auditoría fue dirigida a las zonas de riesgo; no se leyó todo el código del original.
- Esta versión no recibe sola las correcciones del original, que ya va por la v0.12.0 (21 de diciembre de 2026). Conviene
  revisar de vez en cuando si alguna es de seguridad: ver «Traer cambios del original» en la guía.
- Para tener volumen, música y atajos hace falta el agente nativo, y para eso, firmarlo. Consultado el 22 de diciembre de
  2026:

  | Opción | Resultado |
  |---|---|
  | [Certum Open Source, en la nube](https://shop.certum.eu/open-source-code-signing-on-simplysign.html) | 49 € en su tienda, con verificación de identidad. Sin probar |
  | [SignPath Foundation](https://signpath.org/terms) | Gratis, pero no firma versiones modificadas si el original no publica las suyas firmadas |
  | [Azure Artifact Signing](https://learn.microsoft.com/azure/artifact-signing/quickstart) | A título personal, solo para Estados Unidos y Canadá |
  | Certificado autofirmado | Smart App Control no lo acepta |
