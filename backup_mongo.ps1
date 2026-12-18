# Verifica que exista la contrasena
if (-not $env:MONGO_PASS) {
    Write-Host "Define primero la contrasena: `$env:MONGO_PASS = 'tu_contrasena'" -ForegroundColor Red
    exit 1
}

$fecha = Get-Date -Format "yyyyMMdd_HHmmss"
$destino = "$PSScriptRoot\backups"
New-Item -ItemType Directory -Force -Path $destino | Out-Null
$archivo = "bdventas_mongo_$fecha.archive"
$inicio = Get-Date

# Hace el respaldo DENTRO del contenedor
docker exec practicaMongo mongodump -u admin -p $env:MONGO_PASS --authenticationDatabase admin --db BDventas --gzip --archive="/tmp/$archivo"
$codigo = $LASTEXITCODE

# Si salio bien, copia el respaldo a tu carpeta backups
if ($codigo -eq 0) {
    docker cp "practicaMongo:/tmp/$archivo" "$destino\$archivo"
    $codigo = $LASTEXITCODE
}

$duracion = [math]::Round(((Get-Date) - $inicio).TotalSeconds, 2)
$tam = 0
if (Test-Path "$destino\$archivo") { $tam = (Get-Item "$destino\$archivo").Length }
$linea = "$(Get-Date -Format s),mongo,$archivo,codigo=$codigo,duracion_s=$duracion,bytes=$tam"
Add-Content -Path "$destino\respaldos.log" -Value $linea
Write-Host $linea

if ($codigo -ne 0) { Write-Host "ALERTA: el respaldo de MongoDB fallo" -ForegroundColor Red }