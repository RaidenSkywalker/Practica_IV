# Nombre del archivo de respaldo con fecha y hora
$fecha = Get-Date -Format "yyyyMMdd_HHmmss"
$destino = "$PSScriptRoot\backups"
New-Item -ItemType Directory -Force -Path $destino | Out-Null
$archivo = "bdventas_$fecha.dump"
$inicio = Get-Date

# Hace el respaldo DENTRO del contenedor
docker exec practicaPostgres pg_dump -U postgres -Fc -d bdventas -f "/tmp/$archivo"
$codigo = $LASTEXITCODE

# Si salio bien, copia el respaldo a tu carpeta backups
if ($codigo -eq 0) {
    docker cp "practicaPostgres:/tmp/$archivo" "$destino\$archivo"
    $codigo = $LASTEXITCODE
}

# Calcula duracion y tamano, y escribe el registro
$duracion = [math]::Round(((Get-Date) - $inicio).TotalSeconds, 2)
$tam = 0
if (Test-Path "$destino\$archivo") { $tam = (Get-Item "$destino\$archivo").Length }
$linea = "$(Get-Date -Format s),postgres,$archivo,codigo=$codigo,duracion_s=$duracion,bytes=$tam"
Add-Content -Path "$destino\respaldos.log" -Value $linea
Write-Host $linea

# Alerta simple si fallo
if ($codigo -ne 0) { Write-Host "ALERTA: el respaldo de PostgreSQL fallo" -ForegroundColor Red }