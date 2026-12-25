# Modo WSL, sin Docker Desktop (propuesta)

**Estado al 25 de diciembre de 2026:** comprobado que es posible, sin implementar. El modo que se usa es
[Docker](../../README-SEGURO.md#usarlo-con-docker).

## Para qué

Docker Desktop ocupa mucha más memoria que PhoneBox. Medido en un PC con Windows 11 y 32 GB:

| Qué | RAM |
|---|---|
| Programas de Docker Desktop en Windows | unos 800 MB |
| El agente de PhoneBox | unos 100 MB |

Correr el agente en una distribución propia de WSL ahorra esos 800 MB. La máquina virtual de WSL sigue haciendo falta (Docker
también la usa); cuánto ocupa sola no se midió. **El ahorro solo existe con Docker Desktop cerrado.**

Se descartaron Podman y Rancher Desktop, que en Windows también usan WSL, y reescribir un agente mínimo, que sería lo más
ligero pero supone mucho más trabajo y menos funciones.

## Qué se probó

Con una distribución temporal, que ya se borró:

| Prueba | Resultado |
|---|---|
| Crear la distribución desde la imagen actual (`docker export` y `wsl --import`, 233 MB, sin descargar nada) | Funciona |
| Arrancar el agente con Smart App Control activado | Funciona |
| Ajustes desde Windows, en `127.0.0.1` | 401 sin clave y 200 con clave |
| Puerto de la tablet desde Windows, en `127.0.0.1` | Responde (403 sin emparejar) |
| Puerto de la tablet en la dirección de la red local | **No responde: falta un puente** |

## Qué falta hacer

1. **Puente para la tablet.** WSL solo publica sus puertos en `127.0.0.1`. Ninguna de estas opciones se ha probado:
   - Un script de PowerShell que escuche en la dirección local, puerto 8766, y reenvíe a `127.0.0.1:8766`. No necesita
     administrador y sirve la regla de firewall actual. Es la preferida.
   - `netsh interface portproxy`, que necesita administrador y deja un cambio permanente.
   - La red en espejo de WSL (`.wslconfig`), que afecta también a Docker y obliga a reiniciar WSL.
2. **Aislar la distribución.** A diferencia del contenedor, una distribución de WSL ve por defecto los archivos de Windows y
   puede abrir programas de Windows. Hay que desactivarlo en `/etc/wsl.conf` (`[automount] enabled=false` e
   `[interop] enabled=false`) y correr el agente con el usuario `app`. Sin esto, el modo WSL sería menos seguro que Docker.
3. **Conservar los datos.** Copiar el contenido del volumen `phonebox-seguro-datos` a `/datos`, para no perder los ajustes ni
   el emparejamiento de la tablet.
4. **Adaptar los scripts.** `phonebox.ps1` y `metricas.ps1` leen la clave con `docker exec`; aquí sería con
   `wsl -d <distribución>`. Conviene un parámetro para elegir el modo, sin quitar el de Docker.
5. **Poder construirlo sin Docker.** La prueba partió de la imagen de Docker. Queda por ver si basta con compilar para Linux
   desde Windows (`dotnet publish -r linux-x64 --self-contained`) sobre una distribución mínima.
6. **Probar:** reinicio, suspensión del PC, zona horaria y memoria con Docker Desktop cerrado.

## Detalles que ahorran tiempo

- `docker export` no conserva las variables de la imagen. Hay que definir `PHONEBOX_CONTAINER=1`,
  `XDG_CONFIG_HOME=/datos/config`, `XDG_DATA_HOME=/datos/local` y `ASPNETCORE_HTTP_PORTS=` (vacía), además de
  `PHONEBOX_ADVERTISE` y la zona horaria.
- Escribe la configuración y los comandos en un archivo y ejecútalo: PowerShell se come las comillas al pasarlas a `wsl.exe`.
- La distribución se mantuvo en marcha con un `wsl.exe` oculto en primer plano. Si no queda ninguno, WSL puede apagarla.
- Los dos modos no pueden usar a la vez los puertos 8765 y 8766. Para probar junto a Docker, usa `--port 18765` y otro
  puerto en `lan.port`.
- **No ejecutes `wsl --shutdown` con Docker abierto:** detiene también todos sus contenedores. Para parar solo esta
  distribución, `wsl --terminate <distribución>`.
