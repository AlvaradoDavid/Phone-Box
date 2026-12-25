#!/bin/sh
# PhoneBox Seguro: arranca el agente dentro de su distribución de WSL. Lo ejecuta scripts/seguro/phonebox.ps1, como root:
#   phonebox-agente <direcciones de este PC, separadas por comas> <zona horaria>
#
# WSL comparte carpetas entre todas las distribuciones, y en ellas hay conexiones hacia Windows y hacia Docker Desktop. El
# agente arranca en un espacio de montaje propio donde esas carpetas están vacías, con el usuario app y sin ningún
# privilegio, como en el contenedor de Docker. Lo que se tapa aquí sigue igual para las demás distribuciones.
if [ "$PHONEBOX_AISLADO" != 1 ]; then
    [ "$(id -u)" = 0 ] || { echo 'phonebox-agente se arranca como root' >&2; exit 1; }
    PHONEBOX_AISLADO=1 exec unshare --mount --propagation private "$0" "$@"
fi
if [ "$(id -u)" = 0 ]; then
    dns=$(cat /etc/resolv.conf) # es un enlace a /mnt/wsl, que se tapa
    for d in /mnt /run/WSL /tmp; do
        [ -d "$d" ] || continue
        mount -t tmpfs -o nosuid,nodev,noexec,size=64m,mode=755 phonebox "$d" || exit 1
    done
    chmod 1777 /tmp
    mkdir -p /mnt/wsl && printf '%s\n' "$dns" > /mnt/wsl/resolv.conf
    # sin variables de Windows ni de WSL: solo lo que necesita el agente
    exec env -i PHONEBOX_AISLADO=1 PATH=/usr/bin:/bin HOME=/tmp LANG=C.UTF-8 \
        setpriv --reuid=app --regid=app --clear-groups --no-new-privs --bounding-set=-all --inh-caps=-all "$0" "$@"
fi

export PHONEBOX_CONTAINER=wsl PHONEBOX_ADVERTISE="$1" TZ="$2"
export XDG_CONFIG_HOME=/datos/config XDG_DATA_HOME=/datos/local
export ASPNETCORE_HTTP_PORTS= DOTNET_EnableDiagnostics=0 DOTNET_gcServer=0
umask 077
cd /app || exit 1
fallos=0
while :; do
    dotnet PhoneBoxAgent.dll
    codigo=$?
    [ $codigo -eq 0 ] && exit 0
    # 75: los ajustes pidieron reiniciar. Cualquier otro código es un fallo: a los cinco se rinde
    [ $codigo -eq 75 ] || fallos=$((fallos + 1))
    [ $fallos -ge 5 ] && exit $codigo
    sleep 2
done
