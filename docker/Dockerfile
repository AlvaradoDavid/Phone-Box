# PhoneBox Seguro: el agente en un contenedor Linux, para PC con Windows y Smart App Control.
# Se construye desde la raíz del repositorio:  docker build -f docker/Dockerfile -t phonebox-seguro .
# scripts/seguro/docker/phonebox.ps1 lo construye y lo arranca con los puertos y permisos correctos.
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src
COPY agent/PhoneBox.Agent/PhoneBox.Agent.csproj agent/PhoneBox.Agent/
RUN dotnet restore agent/PhoneBox.Agent -p:TargetFramework=net10.0
COPY agent/PhoneBox.Agent agent/PhoneBox.Agent
COPY android/app/src/main/assets/www android/app/src/main/assets/www
RUN dotnet publish agent/PhoneBox.Agent -c Release -f net10.0 -o /app --nologo

FROM mcr.microsoft.com/dotnet/aspnet:10.0
# ASPNETCORE_HTTP_PORTS: la imagen base pide el 8080, que el agente no usa
ENV PHONEBOX_CONTAINER=1 XDG_CONFIG_HOME=/datos/config XDG_DATA_HOME=/datos/local \
    ASPNETCORE_HTTP_PORTS= DOTNET_EnableDiagnostics=0
COPY --from=build /app /app
RUN mkdir /datos && chown app:app /datos
VOLUME /datos
USER app
WORKDIR /app
EXPOSE 8765 8766
ENTRYPOINT ["dotnet", "PhoneBoxAgent.dll"]
