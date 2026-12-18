# Práctica Unidad IV: Desempeño, optimización y monitoreo de bases de datos

Práctica de **PostgreSQL** y **MongoDB** sobre un escenario de ventas, con medición de consultas, diseño de índices, concurrencia, monitoreo y respaldos automatizados.

| | |
|---|---|
| **Alumno** | Zamora Serrano Irvin Donovan |
| **Grupo** | 4-3 |
| **Materia** | Gestión de Seguridad y Desempeño de Bases de Datos |
| **Laboratorios** | 4.1 a 4.7 de la guía práctica de la Unidad IV |

## Informe

El análisis completo (resultados, tablas comparativas, interpretación y capturas) está en **[Informe.md](Informe.md)**.

## Contenido del repositorio

| Elemento | Descripción |
|---|---|
| `Informe.md` | Informe de los laboratorios 4.1 a 4.7, con las capturas incrustadas |
| `img_PracticaIV/` | Capturas de evidencia, organizadas por laboratorio (`Lab-4_1` a `Lab-4_7`) |
| `scripts/` | Scripts de creación y carga de las dos bases de datos |
| `backup_postgres.ps1` | Script de respaldo de PostgreSQL (PowerShell) |
| `backup_mongo.ps1` | Script de respaldo de MongoDB (PowerShell) |
| `backups/respaldos.log` | Registro de los respaldos realizados (fecha, código de salida, duración y tamaño) |
| `notas.md` | Notas de trabajo |
| `.gitignore` | Excluye del repositorio los archivos de respaldo pesados (`.dump` y `.archive`) |

## Entorno

- Windows con Docker Desktop y Visual Studio Code.
- **PostgreSQL 16** en el contenedor `practicaPostgres` (imagen `postgres:16`), base `bdventas`, tabla `ventas`.
- **MongoDB 7** en el contenedor `practicaMongo` (imagen `mongo:7`), base `BDventas`, colección `Ventas`.
- Datos de prueba: **50,000 ventas** en cada motor.

## Cómo reproducir la práctica

### 1. Crear los contenedores

```powershell
docker run --name practicaPostgres -e POSTGRES_PASSWORD=<contraseña> -p 5432:5432 -d postgres:16
docker run --name practicaMongo -e MONGO_INITDB_ROOT_USERNAME=admin -e MONGO_INITDB_ROOT_PASSWORD=<contraseña> -p 27017:27017 -d mongo:7
```

### 2. Cargar los datos

Ejecuta estos comandos desde la carpeta que contiene los scripts.

```powershell
# PostgreSQL
docker cp crea_dbventas.sql practicaPostgres:/tmp/crea_dbventas.sql
docker exec -it practicaPostgres psql -U postgres -f /tmp/crea_dbventas.sql

# MongoDB
docker cp crea_BDventas.js practicaMongo:/tmp/crea_BDventas.js
docker exec -it practicaMongo mongosh -u admin -p <contraseña> --authenticationDatabase admin /tmp/crea_BDventas.js
```

Cada base debe quedar con 50,000 registros.

### 3. Ejecutar los respaldos

```powershell
powershell -ExecutionPolicy Bypass -File .\backup_postgres.ps1

$env:MONGO_PASS = "<contraseña>"
powershell -ExecutionPolicy Bypass -File .\backup_mongo.ps1
```

Los respaldos se guardan en `backups/` y cada ejecución agrega una línea a `backups/respaldos.log`. La contraseña de MongoDB se lee de la variable de entorno `MONGO_PASS` y no está escrita en el script.

## Resumen de resultados

| Laboratorio | Resultado principal |
|---|---|
| **4.1 Diagnóstico** | Sin índices, ambos motores recorren las 50,000 filas/documentos (Seq Scan y COLLSCAN) para devolver 20 a 30 resultados. El cuello de botella es lógico, no de hardware (CPU de los contenedores por debajo del 1 %) |
| **4.2 Optimización** | Reescribir la consulta (rango de fechas y proyección) mejora el tiempo en PostgreSQL de 10.4 ms a 4.8 ms; `ANALYZE` corrige la estimación del optimizador de 93 a 59 filas (70 reales) |
| **4.3 Índices** | Consulta por cliente: PostgreSQL de 21.5 ms a 0.37 ms y MongoDB de 55 ms a 2 ms. Costo: insertar 20,000 filas en PostgreSQL pasó de 61.2 ms a 88.6 ms (aprox. +45 %) |
| **4.4 Agregaciones** | El índice compuesto `{estado, fecha_venta}` evita el ordenamiento en memoria y alimenta el `$match` del pipeline; comparación de diseño referenciado y desnormalizado |
| **4.5 Concurrencia** | Bloqueo de fila observado con `pg_stat_activity`, deadlock detectado por PostgreSQL y `$inc` atómico en MongoDB (contador final de 2000) |
| **4.6 Monitoreo** | Métricas de ambos motores, tablero propuesto con tres alertas y diagnóstico de una consulta lenta simulada |
| **4.7 Automatización** | Respaldos automatizados con registro y restauración verificada: 50,000 registros recuperados en cada base de prueba |

## Nota de seguridad

Las contraseñas usadas en los contenedores son de práctica y solo funcionan en un entorno local. En un entorno real no se escriben en texto plano ni se suben a un repositorio.