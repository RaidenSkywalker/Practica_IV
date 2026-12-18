# Informe de práctica: Unidad IV
## Desempeño, optimización y monitoreo de bases de datos (PostgreSQL y MongoDB)

| | |
|---|---|
| **Alumno** | Zamora Serrano Irvin Donovan |
| **Grupo** | 4-3 |
| **Materia** | Gestión de Seguridad y Desempeño de Bases de Datos |
| **Práctica** | Guía práctica Unidad IV, laboratorios 4.1 a 4.7 |
| **Mes** | Diciembre de 2026 |

> Las capturas citadas están en la carpeta `img_PracticaIV/`. Los tiempos y cifras se tomaron directamente de esas capturas.

---

## Resumen

- Se prepararon dos bases de datos de prueba con **50,000 ventas** cada una (PostgreSQL 16.15 y MongoDB 7.0.48), ejecutadas en contenedores Docker sobre Windows.
- **4.1 y 4.2.** Sin índices, ambos motores recorren las 50,000 filas/documentos (Seq Scan y COLLSCAN) para devolver entre 20 y 73 resultados. El cuello de botella es lógico (falta de índice), no de hardware: la CPU de los contenedores estuvo por debajo del 1 %.
- **4.3.** El índice simple en `idcliente` redujo la consulta en PostgreSQL de 21.5 ms a 0.37 ms y en MongoDB de 55 ms a 2 ms. A cambio, insertar 20,000 filas en PostgreSQL pasó de 61.2 ms a 88.6 ms (+45 %).
- **4.4.** El índice compuesto `{estado, fecha_venta}` evita el ordenamiento en memoria y alimenta el `$match` de una agregación; se comparó un diseño referenciado contra uno desnormalizado.
- **4.5.** Se observó un bloqueo de fila, un deadlock detectado por PostgreSQL y la atomicidad de `$inc` en MongoDB (contador final de 2000).
- **4.6 y 4.7.** Se obtuvieron métricas, se propuso un tablero con alertas, se diagnosticó una consulta lenta simulada y se automatizaron respaldos de ambos motores con restauración verificada (50,000 registros en cada base de prueba).

---

## 0. Entorno y preparación

| Componente | Detalle |
|---|---|
| Anfitrión | Windows, con Docker Desktop y Visual Studio Code |
| PostgreSQL | Contenedor `practicaPostgres` (imagen `postgres:16`), PostgreSQL 16.15, puerto 5432, base `bdventas`, tabla `ventas` |
| MongoDB | Contenedor `practicaMongo` (imagen `mongo:7`), MongoDB 7.0.48, mongosh 2.14.3, puerto 27017, base `BDventas`, colección `Ventas` |
| Memoria visible para Docker | 7.603 GiB (límite mostrado por `docker stats`) |
| Datos | 50,000 ventas por motor (ciudades de Sinaloa, estados Pagada/Pendiente, fechas 2025-01-01 a 2026-11-30) |

**Cómo se generaron los datos.** En PostgreSQL se usó `generate_series(1, 50000)` con `random()`, por lo que los valores cambian en cada carga. En MongoDB se ejecutó `crea_BDventas.js`, que genera los documentos con fórmulas deterministas, con validación `$jsonSchema`. Por eso **las dos bases no tienen exactamente la misma distribución**: por ejemplo, el cliente 101 tiene 30 ventas en PostgreSQL y 20 en MongoDB. Las comparaciones entre motores son cualitativas; las comparaciones válidas son siempre "antes y después" dentro del mismo motor.

**Verificación inicial:** `SELECT COUNT(*) FROM ventas` y `db.Ventas.countDocuments()` devolvieron **50000** en ambos casos.

**Metodología.** Se midió antes y después de cada cambio, modificando una sola variable a la vez. En PostgreSQL se usó `EXPLAIN (ANALYZE, BUFFERS)` y en MongoDB `explain("executionStats")`. Cuando se repitió una consulta, se anotó la ejecución que aparece en la captura.

![Creación de los contenedores practicaPostgres y practicaMongo](img_PracticaIV/contenedores_02.png)

![Creación de bdventas, tabla ventas y carga de 50,000 registros en PostgreSQL](img_PracticaIV/crea_bdventas_sql.png)

![Ejecución de crea_BDventas.js en MongoDB](img_PracticaIV/crea_BDventas_js.png)

![Verificación: 50000 registros en PostgreSQL](img_PracticaIV/comprobacion_sql.png)

![Verificación: 50000 documentos en MongoDB](img_PracticaIV/comprobacion_js.png)


---

## Laboratorio 4.1: Diagnóstico inicial

**Objetivo.** Medir una consulta por cliente en ambos motores sin índices, recopilar métricas básicas y plantear hipótesis de cuello de botella.

**Consulta.** Cliente 101, en PostgreSQL `EXPLAIN (ANALYZE, BUFFERS) SELECT * FROM ventas WHERE idcliente = 101;` y en MongoDB `db.Ventas.find({idcliente:101}).explain("executionStats").executionStats`.

### Resultados de la consulta (sin índices adicionales)

| Métrica | PostgreSQL | MongoDB |
|---|---|---|
| Estrategia | Seq Scan | COLLSCAN |
| Filas/documentos examinados | 50,000 (30 devueltas y 49,970 descartadas por el filtro) | 50,000 |
| Devueltos | 30 | 20 |
| Claves de índice examinadas | n/a | 0 |
| Tiempo de ejecución | 3.672 ms (2.ª ejecución; la 1.ª fue de 5.567 ms) | 48 ms |
| Buffers | `shared hit=422` (todo servido desde caché) | n/a |
| Estimación del optimizador | 93 filas (reales: 30) | n/a |

### Métricas del servidor

| Métrica | PostgreSQL | MongoDB |
|---|---|---|
| Versión | 16.15 (Debian 16.15-1.pgdg13+2) | 7.0.48 |
| Tamaño | Base: 12 MB. Tabla con su índice: 4512 kB | `dataSize` 5,394,994 B, `storageSize` 1,826,816 B, `totalSize` 2,363,392 B |
| Conexiones / sesiones | 2 sesiones en `pg_stat_activity` (1 `idle`, 1 `active`, que es la propia consulta) | `current` 6, `active` 2, `available` 99,642 |
| Actividad acumulada | `xact_commit` 18, `xact_rollback` 0, `tup_inserted` 50,046, `tup_deleted` 0 | `opcounters`: insert 50,000, command 120 |
| Memoria del motor | n/a | residente 186 MB, virtual 609 MB |
| CPU y memoria del contenedor (`docker stats`) | 0.00 % CPU, 51.77 MiB (0.66 %) | 0.14 % CPU, 285.8 MiB (3.67 %) |

### Hipótesis de cuello de botella

| Hipótesis | Evidencia observada | Qué la confirmaría |
|---|---|---|
| **H1. Falta de índice en `idcliente`.** | Seq Scan y COLLSCAN revisan 50,000 registros para devolver 30 y 20; PostgreSQL descartó 49,970 filas. | Que, al crear el índice, el plan pase a usar índice y examine casi solo las filas devueltas (se confirmó en el 4.3). |
| **H2. Estadísticas del optimizador ausentes o desactualizadas (PostgreSQL).** | El optimizador estimó 93 filas y devolvió 30. | Revisar `pg_stat_user_tables` y ejecutar `ANALYZE` (se verificó en el 4.2: `last_analyze` y `last_autoanalyze` estaban vacíos). |

Se descartó un cuello de botella de recursos: la CPU de los contenedores estuvo en 0.14 % y 0.00 %, y la memoria usada era mínima frente a los 7.6 GiB disponibles.

**Conclusión 4.1.** Con 50,000 registros el tiempo de respuesta ya es de milisegundos, pero el trabajo es innecesario: el motor revisa toda la tabla para devolver menos del 0.1 % de los datos. Ese costo crecería linealmente con el volumen. La mejora debe venir de índices, no de hardware.

<details><summary>Capturas del laboratorio 4.1</summary>

![PostgreSQL: plan de ejecución de la consulta por cliente](img_PracticaIV/Lab-4_1/pg/2-timing_02_pg.png)

![PostgreSQL: versión](img_PracticaIV/Lab-4_1/pg/3-version_pg.png)

![PostgreSQL: tamaño de la base](img_PracticaIV/Lab-4_1/pg/3-tama%C3%B1o_bd_pg.png)

![PostgreSQL: tamaño de la tabla](img_PracticaIV/Lab-4_1/pg/3-tama%C3%B1o_tabla_pg.png)

![PostgreSQL: sesiones activas (pg_stat_activity)](img_PracticaIV/Lab-4_1/pg/3-pid_pg.png)

![PostgreSQL: pg_stat_database](img_PracticaIV/Lab-4_1/pg/3-dataname_pg.png)

![MongoDB: conexión y versión](img_PracticaIV/Lab-4_1/mongodb/1-mongo_mdb.png)

![MongoDB: executionStats de la consulta por cliente](img_PracticaIV/Lab-4_1/mongodb/2-ventas_mdb.png)

![MongoDB: connections](img_PracticaIV/Lab-4_1/mongodb/3-conection_mdb.png)

![MongoDB: opcounters](img_PracticaIV/Lab-4_1/mongodb/3-counters_mdb.png)

![MongoDB: memoria](img_PracticaIV/Lab-4_1/mongodb/3-mem_mdb.png)

![MongoDB: db.stats()](img_PracticaIV/Lab-4_1/mongodb/3-stats_mdb.png)

![docker stats de ambos contenedores](img_PracticaIV/Lab-4_1/Stats.png)


</details>

---

## Laboratorio 4.2: Optimización comparativa

**Objetivo.** Medir una consulta con filtro por fecha, reescribirla (rango en lugar de función y proyección de solo las columnas necesarias), actualizar estadísticas y comparar. Las 50,000 ventas cubren el requisito de al menos 10,000 registros. No se crearon índices en este laboratorio.

### PostgreSQL (fecha 2026-01-10)

| Paso | Consulta | Plan | Filas estimadas / reales | Descartadas | Tiempo de ejecución |
|---|---|---|---|---|---|
| Antes | `SELECT * ... WHERE DATE(fecha_venta) = DATE '2026-01-10'` | Seq Scan | 93 / 70 | 49,930 | 10.406 ms |
| Reescrita | `SELECT id, idcliente, importe ... WHERE fecha_venta >= '2026-01-10' AND fecha_venta < '2026-01-11'` | Seq Scan | 93 / 70 | 49,930 | 4.793 ms |
| Tras `ANALYZE ventas` | La misma consulta reescrita | Seq Scan | 59 / 70 | 49,930 | 5.015 ms |

Estadísticas (`pg_stat_user_tables`): antes del `ANALYZE`, `last_analyze` y `last_autoanalyze` estaban **vacíos**, con `n_live_tup` = 50,000. Después, `last_analyze` quedó registrado.

### MongoDB (fecha 2026-01-10)

| Paso | Consulta | Etapas | Examinados | Devueltos | Tiempo |
|---|---|---|---|---|---|
| Antes | `$expr` con `$dateToString` sobre `fecha_venta` | COLLSCAN | 50,000 docs, 0 claves | 73 | 24 ms |
| Reescrita | Rango `$gte`/`$lt` y proyección `{idcliente:1, importe:1}` | PROJECTION_SIMPLE sobre COLLSCAN | 50,000 docs, 0 claves | 73 | 29 ms (1.ª) y 14 ms (2.ª) |

Estadísticas de la colección (`db.Ventas.stats()`): `count` 50,000, `size` 5,394,994 B, `storageSize` 1,826,816 B, `totalIndexSize` 536,576 B (solo el índice `_id`).

### Interpretación

- **PostgreSQL.** La reescritura redujo el tiempo de 10.4 ms a 4.8 ms. Ese beneficio viene sobre todo de la **proyección** (ancho de fila de 154 a 24 bytes en el plan), no del filtro: como `fecha_venta` es de tipo `DATE`, el optimizador ya había simplificado `DATE(fecha_venta)` a `fecha_venta = '2026-01-10'::date`. El plan siguió siendo Seq Scan porque no hay índice; la forma por rango empieza a rendir cuando existe un índice sobre `fecha_venta`.
- **`ANALYZE`.** Cambió la estimación de filas de 93 (valor por defecto sin estadísticas) a 59, más cercana a las 70 reales. El plan y el tiempo no cambiaron, porque la mejor opción disponible seguía siendo recorrer la tabla.
- **MongoDB.** Ambas versiones hacen COLLSCAN de los 50,000 documentos. La diferencia de tiempo (24, 29 y 14 ms) corresponde a variación entre ejecuciones y a la caché: la primera ejecución de la consulta reescrita fue más lenta que la original y la segunda más rápida. La proyección reduce los datos enviados al cliente, no los documentos examinados. MongoDB no tiene un `ANALYZE` manual equivalente, por lo que el paso de estadísticas se resolvió consultando `db.Ventas.stats()`.

**Conclusión 4.2.** Reescribir una consulta mejora cuando reduce datos transferidos o permite usar un índice. Sin índice, el número de registros examinados no cambia.

<details><summary>Capturas del laboratorio 4.2</summary>

![PostgreSQL: estadísticas antes de ANALYZE](img_PracticaIV/Lab-4_2/pg/1-Stats_actuales_%284_2-A%29.png)

![PostgreSQL: consulta original](img_PracticaIV/Lab-4_2/pg/2-consulta-antes-02_%284_2-B%29.png)

![PostgreSQL: consulta reescrita](img_PracticaIV/Lab-4_2/pg/3-consulta-reescrita-02_pg.png)

![PostgreSQL: ANALYZE y estadísticas actualizadas](img_PracticaIV/Lab-4_2/pg/4-actualizar-stats_pg.png)

![PostgreSQL: consulta reescrita tras ANALYZE](img_PracticaIV/Lab-4_2/pg/5-consulta-actualizada-02_pg.png)

![MongoDB: consulta original](img_PracticaIV/Lab-4_2/mongodb/1-consulta-antes_mdb.png)

![MongoDB: consulta reescrita (parte 1)](img_PracticaIV/Lab-4_2/mongodb/2-consulta-reescrita-02_1_mdb.png)

![MongoDB: consulta reescrita (parte 2)](img_PracticaIV/Lab-4_2/mongodb/2-consulta-reescrita-02_2_mdb.png)

![MongoDB: db.Ventas.stats() (parte 1)](img_PracticaIV/Lab-4_2/mongodb/3-stats-01_mdb.png)

![MongoDB: db.Ventas.stats() (parte 2)](img_PracticaIV/Lab-4_2/mongodb/3-stats-02_mdb.png)


</details>

---

## Laboratorio 4.3: Diseño y evaluación de índices

**Objetivo.** Medir una búsqueda por cliente y una búsqueda por estado y fecha sin índices específicos, crear un índice simple y uno compuesto en cada motor, repetir las mediciones y cuantificar el costo de escritura.

**Índices creados**

```sql
-- PostgreSQL
CREATE INDEX idx_ventas_cliente ON ventas(idcliente);
CREATE INDEX idx_ventas_estado_fecha ON ventas(estado, fecha_venta);
ANALYZE ventas;
```
```js
// MongoDB
db.Ventas.createIndex({ idcliente: 1 })
db.Ventas.createIndex({ estado: 1, fecha_venta: -1 })
```

**Consultas medidas.** (A) por cliente, `idcliente = 101`. (B) por estado y rango de fechas, `estado = 'Pagada'` y fechas de enero de 2026, devolviendo solo el importe. (C) inserción de 20,000 filas/documentos de prueba (en PostgreSQL dentro de `BEGIN ... ROLLBACK` para no alterar los datos; en MongoDB se borraron después con `deleteMany` y se verificó que la colección volviera a 50,000).

### PostgreSQL

| Prueba | Sin índices adicionales | Con índices |
|---|---|---|
| A. Por cliente | Seq Scan; 49,970 descartadas; `shared hit=422`; **21.547 ms** (estimó 24 filas, reales 30) | Bitmap Index Scan en `idx_ventas_cliente` y Bitmap Heap Scan; `shared hit=29 read=2` (más 2 lecturas del índice); **0.371 ms** |
| B. Estado y fechas | Seq Scan; 48,852 descartadas; `shared hit=422`; **3.039 ms** (1,148 filas) | Bitmap Index Scan en `idx_ventas_estado_fecha`; `shared hit=398 read=3`; **2.413 ms** (1,148 filas) |
| C. Insertar 20,000 filas | **61.182 ms** | **88.613 ms** (+27.4 ms, aprox. +45 %) |

Tamaño de los índices: `ventas_pkey` 1552 kB, `idx_ventas_cliente` 392 kB, `idx_ventas_estado_fecha` 392 kB.

### MongoDB

| Prueba | Sin índices adicionales | Con índices |
|---|---|---|
| A. Por cliente | COLLSCAN; 50,000 docs examinados; 0 claves; 20 devueltos; **55 ms** | IXSCAN (`idcliente_1`) y FETCH; 20 claves y 20 docs examinados; **2 ms** |
| B. Estado y fechas | COLLSCAN; 50,000 docs; 1,550 devueltos; **31 ms** | IXSCAN (`estado_1_fecha_venta_-1`); 1,550 claves y 1,550 docs; **5 ms** |
| C. Insertar 20,000 docs | **202 ms** (1.ª corrida) y **133 ms** (2.ª) | **212 ms** |

Tamaño de los índices: `_id_` 839,680 B, `idcliente_1` 299,008 B, `estado_1_fecha_venta_-1` 589,824 B.

### Interpretación

1. **Lectura por cliente (alta selectividad).** Es el caso ideal: el cliente 101 representa aproximadamente el 0.06 % de la tabla (30 de 50,000) en PostgreSQL y el 0.04 % (20 de 50,000) en MongoDB. El índice pasó de revisar todo a leer solo lo necesario. En PostgreSQL la mejora fue de 21.5 ms a 0.37 ms (unas 58 veces). Esa base de 21.5 ms corresponde a una ejecución en frío; en el 4.1 la misma consulta marcó 3.67 ms con la caché ya caliente, de modo que frente a ese valor la mejora es de unas 10 veces. En MongoDB, de 55 ms a 2 ms.
2. **Estado y fechas (selectividad media).** En PostgreSQL la ganancia fue pequeña (3.0 ms a 2.4 ms) porque el filtro devuelve 1,148 filas distribuidas en 398 de las 422 páginas de la tabla; el motor tiene que visitar casi todas de todos modos. En MongoDB la mejora fue mayor (31 ms a 5 ms) porque el `IXSCAN` examina solo las 1,550 claves y documentos que cumplen el filtro en vez de 50,000.
3. **Costo de escritura.** En PostgreSQL, mantener dos índices adicionales aumentó el tiempo de inserción de 61.2 ms a 88.6 ms (aprox. +45 %). En MongoDB la diferencia no es concluyente: sin índices adicionales se midieron 202 ms y 133 ms, y con índices 212 ms. La variación entre corridas del mismo caso es comparable a la diferencia buscada; para cuantificarla con rigor habría que repetir la prueba varias veces y promediar.
4. **Espacio.** Los índices ocupan almacenamiento: en PostgreSQL 392 kB cada uno y en MongoDB entre 0.3 MB y 0.6 MB, además de trabajo en cada escritura.

### Propuesta de conjunto mínimo de índices (punto 15)

| Índice | Decisión | Justificación |
|---|---|---|
| `idcliente` (simple) | **Crear** | Búsqueda frecuente, alta selectividad, mejora medida de 10 a 58 veces en PostgreSQL y unas 27 veces en MongoDB. |
| `(estado, fecha_venta)` compuesto | **Crear** | Cubre filtros por estado con rango de fechas y, en MongoDB, también el ordenamiento por fecha (laboratorio 4.4). |
| `estado` solo | No crear | Solo 2 valores distintos, y cada uno concentra una parte muy grande de las filas (en MongoDB, 35,002 de 50,000 son Pagada): selectividad muy baja. Además, el compuesto ya lo cubre como prefijo. |
| `ciudad` | No crear | Solo 5 valores distintos; las consultas por ciudad devolverían alrededor del 20 % de la tabla y el escaneo completo es comparable. |
| `importe` | No crear | Se usa para sumar, no para filtrar; costaría escrituras sin beneficio demostrado. |
| `fecha_venta` solo | No crear por ahora | No es prefijo del compuesto; solo se justificaría si aparecen consultas reales por fecha sin filtrar por estado. |

**Conclusión 4.3.** Los índices correctos convierten recorridos completos en accesos directos, pero el beneficio depende de la selectividad del filtro y se paga con espacio y escrituras más lentas. Por eso se propone un conjunto mínimo de dos índices en lugar de indexar cada columna.

<details><summary>Capturas del laboratorio 4.3: PostgreSQL</summary>

![A. Por cliente, sin índice](img_PracticaIV/Lab-4_3/pg/1-lectura_pg.png)

![B. Estado y fechas, sin índice](img_PracticaIV/Lab-4_3/pg/2-busqueda-edo-date_pg.png)

![C. Inserción de 20,000 filas, sin índices adicionales](img_PracticaIV/Lab-4_3/pg/3-insercion_pg.png)

![Creación de los índices y su tamaño](img_PracticaIV/Lab-4_3/pg/4-creacion-index_pg.png)

![A. Por cliente, con índice](img_PracticaIV/Lab-4_3/pg/1-lectura-index_pg.png)

![B. Estado y fechas, con índice](img_PracticaIV/Lab-4_3/pg/2-busqueda-edo-date-index_pg.png)

![C. Inserción de 20,000 filas, con índices](img_PracticaIV/Lab-4_3/pg/3-insercion-index_pg.png)


</details>

<details><summary>Capturas del laboratorio 4.3: MongoDB</summary>

![A. Por cliente, sin índice](img_PracticaIV/Lab-4_3/mongodb/1-lectura_mdb.png)

![B. Estado y fechas, sin índice (parte 1)](img_PracticaIV/Lab-4_3/mongodb/2-busqueda-01_mdb.png)

![B. Estado y fechas, sin índice (parte 2)](img_PracticaIV/Lab-4_3/mongodb/2-busqueda-02_mdb.png)

![Consultas sin índice y primera inserción de prueba (202 ms)](img_PracticaIV/Lab-4_3/mongodb/3%20en%201.png)

![C. Segunda inserción de prueba, sin índices adicionales (133 ms)](img_PracticaIV/Lab-4_3/mongodb/3-insercion_mdb.png)

![Limpieza de los documentos de prueba y conteo de 50,000](img_PracticaIV/Lab-4_3/mongodb/verificacion.png)

![Creación de los índices y su tamaño](img_PracticaIV/Lab-4_3/mongodb/4-creacion-index_mdb.png)

![A. Por cliente, con índice](img_PracticaIV/Lab-4_3/mongodb/1-lectura-index_mdb.png)

![A. Por cliente, con índice (detalle 1)](img_PracticaIV/Lab-4_3/mongodb/1-lectura-index-01_mdb.png)

![A. Por cliente, con índice (detalle 2)](img_PracticaIV/Lab-4_3/mongodb/1-lectura-index-02_mdb.png)

![B. Estado y fechas, con índice](img_PracticaIV/Lab-4_3/mongodb/2-busqueda-index_mdb.png)

![B. Estado y fechas, con índice (detalle 1)](img_PracticaIV/Lab-4_3/mongodb/2-busqueda-index-01_mdb.png)

![B. Estado y fechas, con índice (detalle 2)](img_PracticaIV/Lab-4_3/mongodb/2-busqueda-index-02_mdb.png)

![C. Inserción de 20,000 documentos, con índices (212 ms)](img_PracticaIV/Lab-4_3/mongodb/3-insercion-index_mdb.png)


</details>

---

## Laboratorio 4.4: Diseño documental y agregaciones (MongoDB)

**Objetivo.** Probar el índice compuesto con una consulta filtrada y ordenada, construir un pipeline de agregación y comparar un diseño referenciado contra uno desnormalizado. Se reutilizó el índice `{estado:1, fecha_venta:-1}` creado en el 4.3.

### 1. Consulta filtrada y ordenada

`db.Ventas.find({estado:"Pagada"}).sort({fecha_venta:-1})`

| Métrica | Resultado |
|---|---|
| Etapas | IXSCAN (índice `estado_1_fecha_venta_-1`) y FETCH |
| Devueltos / claves examinadas / documentos examinados | 35,002 / 35,002 / 35,002 |
| Tiempo | 116 ms |
| Ordenamiento | **No hay etapa SORT**: el índice ya entrega los documentos en el orden pedido (límites `fecha_venta: [MaxKey, MinKey]`) |

No se examinan documentos sobrantes: se examinan exactamente los 35,002 que cumplen el filtro.

### 2. Pipeline de ventas agrupadas por cliente

```js
db.Ventas.aggregate([
  {$match:{estado:"Pagada"}},
  {$group:{_id:"$idcliente", totalVentas:{$sum:"$importe"}, operaciones:{$sum:1}}},
  {$sort:{totalVentas:-1}},
  {$limit:10}
])
```

Los 10 clientes con mayor monto en ventas pagadas:

| Cliente (`_id`) | Total de ventas | Operaciones |
|---|---|---|
| 81 | 164,180 | 20 |
| 2491 | 163,360 | 20 |
| 2051 | 162,960 | 20 |
| 341 | 162,940 | 20 |
| 2401 | 162,540 | 20 |
| 1961 | 162,140 | 20 |
| 251 | 162,120 | 20 |
| 2311 | 161,720 | 20 |
| 601 | 161,700 | 20 |
| 1871 | 161,320 | 20 |

**Plan de ejecución del pipeline** (`explain("executionStats")`): el `$match` usa el índice compuesto (PROJECTION_SIMPLE, FETCH e IXSCAN), con 35,002 claves y documentos examinados y un tiempo total de **80 ms**. La etapa `$group` generó 2,500 grupos y usó unos 249,000 bytes de memoria por acumulador, sin derramar a disco (`usedDisk: false`); el `$sort` con `$limit: 10` también se resolvió en memoria.

**Interpretación.** El índice ayuda a la etapa `$match`, que es la que reduce el volumen que entra al pipeline. `$group` y `$sort` no se benefician del índice y se resuelven en memoria; para este tamaño no hay problema. Una mejora posible (no ejecutada en este laboratorio) sería un índice que además contenga `idcliente` e `importe` para evitar la etapa FETCH.

### 3. Diseño referenciado contra desnormalizado

Se crearon tres colecciones de prueba (`venta_ref`, `cliente_ref` y `venta_desnorm`) y se eliminaron al terminar.

| Aspecto | Referenciado (`venta_ref` + `cliente_ref`) | Desnormalizado (`venta_desnorm`) |
|---|---|---|
| Lectura de una venta con datos del cliente | Requiere `$lookup` (equivalente a un join), más trabajo | Un solo documento con el cliente y los productos incrustados |
| Actualizar un dato del cliente (por ejemplo, el nombre) | Se cambia en un solo lugar | Hay que actualizar todas las copias en las ventas |
| Consistencia | Alta | Riesgo de copias desactualizadas |
| Tamaño y crecimiento del documento | Pequeño y estable | Crece con los arreglos; límite de 16 MB por documento |
| Conviene cuando | Los datos del cliente cambian o se reutilizan mucho | Los datos se leen juntos y cambian poco |

**Decisión de diseño.** Para el escenario de la tienda, donde el reporte principal de ventas se lee muy seguido y el nombre o la ciudad del cliente cambian poco, se recomienda un modelo **híbrido**: mantener la venta con `idcliente` y duplicar solo los campos de lectura frecuente (nombre y ciudad), dejando el resto del cliente en su propia colección. Así se evita el `$lookup` en las consultas habituales sin duplicar datos que cambian.

**Conclusión 4.4.** Un índice alineado con el filtro y el orden de la consulta evita ordenamientos en memoria y reduce lo que entra al pipeline; el diseño del documento debe decidirse por los patrones de lectura y la frecuencia de cambio de los datos.

<details><summary>Capturas del laboratorio 4.4</summary>

![Consulta filtrada y ordenada con índice (parte 1)](img_PracticaIV/Lab-4_4/mongodb/1-consulta-filtrada-index_01.png)

![Consulta filtrada y ordenada con índice (parte 2)](img_PracticaIV/Lab-4_4/mongodb/1-consulta-filtrada-index_02.png)

![Pipeline: top 10 de clientes](img_PracticaIV/Lab-4_4/mongodb/2-ventas-agrupadas.png)

![Plan de ejecución del pipeline (1 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_01.png)

![Plan de ejecución del pipeline (2 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_02.png)

![Plan de ejecución del pipeline (3 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_03.png)

![Plan de ejecución del pipeline (4 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_04.png)

![Plan de ejecución del pipeline (5 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_05.png)

![Plan de ejecución del pipeline (6 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_06.png)

![Plan de ejecución del pipeline (7 de 7)](img_PracticaIV/Lab-4_4/mongodb/3-plan-exec_07.png)

![Diseño referenciado: inserción](img_PracticaIV/Lab-4_4/mongodb/4-agregar-ref.png)

![Diseño desnormalizado: inserción](img_PracticaIV/Lab-4_4/mongodb/4-agregar-desnorm.png)

![Diseño referenciado: lectura con $lookup](img_PracticaIV/Lab-4_4/mongodb/4-leer-ref.png)

![Diseño desnormalizado: lectura](img_PracticaIV/Lab-4_4/mongodb/4-leer-desnorm.png)

![Limpieza de las colecciones de prueba](img_PracticaIV/Lab-4_4/mongodb/limpieza.png)


</details>

---

## Laboratorio 4.5: Concurrencia controlada

### PostgreSQL: bloqueo de fila

Se abrieron dos sesiones (Terminal 1 y Terminal 2) sobre `bdventas`. Valor inicial de `importe` en `id = 1`: **10717.05**.

| Paso | Sesión | Acción | Resultado |
|---|---|---|---|
| 1 | Terminal 1 | `BEGIN; UPDATE ventas SET importe = importe + 1 WHERE id = 1;` | `UPDATE 1`. El prompt queda como `bdventas=*#`, con transacción abierta y sin confirmar |
| 2 | Terminal 2 | `UPDATE ventas SET importe = importe + 5 WHERE id = 1;` | **Se queda esperando**: no devuelve resultado |
| 3 | Terminal 1 | Consulta a `pg_stat_activity` con `wait_event_type = 'Lock'` | Aparece el `pid 174`, `wait_event_type = Lock`, `wait_event = transactionid`, `state = active`, con el `UPDATE ... + 5` como consulta |
| 4 | Terminal 1 | `COMMIT;` | La Terminal 2 se libera al instante y responde `UPDATE 1` |
| 5 | Terminal 2 | `SELECT id, importe FROM ventas WHERE id = 1;` | **10723.05** = 10717.05 + 1 + 5: no se perdió ninguna actualización |

Al hacer `COMMIT` en la Terminal 2 apareció `WARNING: there is no transaction in progress`. Es normal: esa sesión trabaja en autocommit y su `UPDATE` ya se había confirmado solo.

**Interpretación.** La segunda sesión esperó porque la fila `id = 1` estaba bloqueada por una transacción abierta. PostgreSQL serializa las escrituras sobre la misma fila y las lecturas no se bloquean (MVCC). Cuanto más larga sea la transacción, más tiempo esperan las demás.

### PostgreSQL: deadlock (solo en laboratorio)

| Paso | Sesión | Acción |
|---|---|---|
| 1 | Terminal 1 | `BEGIN; UPDATE ... WHERE id = 1;` (bloquea la fila 1) |
| 2 | Terminal 2 | `BEGIN; UPDATE ... WHERE id = 2;` (bloquea la fila 2) |
| 3 | Terminal 1 | `UPDATE ... WHERE id = 2;` (espera a la Terminal 2) |
| 4 | Terminal 2 | `UPDATE ... WHERE id = 1;` (espera a la Terminal 1: espera circular) |

**Resultado.** Pasado aproximadamente un segundo, PostgreSQL detectó el ciclo y canceló la transacción de la Terminal 2:

```
ERROR:  deadlock detected
DETAIL:  Process 174 waits for ShareLock on transaction 757; blocked by process 167.
Process 167 waits for ShareLock on transaction 758; blocked by process 174.
```

La Terminal 1 pudo completar su `UPDATE` de la fila 2 (`UPDATE 1`) y se cerró con `ROLLBACK`.

**Prevención.** Acceder a los recursos siempre en el mismo orden (por ejemplo, siempre la fila con menor `id` primero), mantener transacciones cortas y reintentar de forma controlada la transacción que el motor aborte.

### MongoDB: `$inc` atómico con dos clientes

Se creó `db.contador` con `{ _id: "test", valor: 0 }`. Dos sesiones de `mongosh` ejecutaron, a la vez, un ciclo de 1,000 actualizaciones `updateOne({_id:"test"}, {$inc:{valor:1}})`.

**Resultado.** `db.contador.findOne()` devolvió `{ _id: 'test', valor: 2000 }`.

**Interpretación.** Las 2,000 actualizaciones se aplicaron sin perderse ninguna. `$inc` es una operación atómica a nivel de documento: el motor lee, suma y escribe como una sola operación, sin que otra sesión se interponga. Esto evita la condición de carrera que ocurriría si la aplicación leyera el valor, lo sumara y lo escribiera.

**Conclusión 4.5.** Los bloqueos son el mecanismo normal de coordinación; el problema está en las transacciones largas y en el orden inconsistente de acceso. Las actualizaciones atómicas reducen conflictos.

<details><summary>Capturas del laboratorio 4.5</summary>

![Valor inicial de importe (10717.05)](img_PracticaIV/Lab-4_5/pg/importe_antes.png)

![Terminal 1: transacción abierta](img_PracticaIV/Lab-4_5/pg/Paso1_terminal1.png)

![Terminal 2: UPDATE en espera](img_PracticaIV/Lab-4_5/pg/Paso1_terminal2.png)

![Terminal 1: pg_stat_activity con la sesión en Lock](img_PracticaIV/Lab-4_5/pg/quien-espera_terminal1.png)

![Terminal 2: UPDATE liberado y resultado final](img_PracticaIV/Lab-4_5/pg/quien-espera_terminal2.png)

![Deadlock: Terminal 1](img_PracticaIV/Lab-4_5/pg/deadlock-terminal1.png)

![Deadlock: Terminal 2 con el error](img_PracticaIV/Lab-4_5/pg/deadlock-terminal2.png)

![MongoDB: cliente 1 con el ciclo de $inc](img_PracticaIV/Lab-4_5/mongodb/contador_terminal1.png)

![MongoDB: cliente 2 con el ciclo de $inc](img_PracticaIV/Lab-4_5/mongodb/resultado_terminal2.png)

![MongoDB: valor final del contador (2000)](img_PracticaIV/Lab-4_5/mongodb/valor-contador.png)


</details>

---

## Laboratorio 4.6: Tablero y diagnóstico

### Métricas obtenidas

| Métrica | PostgreSQL | MongoDB |
|---|---|---|
| Tamaño | Base: 19 MB. Tabla con índices: 11 MB | `dataSize` 5,394,994 B, `storageSize` 2,064,384 B, 3 índices con `indexSize` 1,875,968 B, `totalSize` 3,949,352 B |
| Conexiones | 1 conexión a `bdventas`, con `max_connections` = 100 (1 %) | `current` 11, `active` 3, `available` 99,637, `totalCreated` 60, `rejected` 0 |
| Operaciones acumuladas | `xact_commit` 58, `xact_rollback` 6, `tup_inserted` 110,062, `tup_updated` 17, `tup_deleted` 0 | `opcounters`: insert 110,004, query 7, update 2,000, delete 3, command 2,937 |
| Consultas activas | Solo la propia consulta de diagnóstico (`pid 191`) | Solo operaciones internas de `admin.$cmd` |
| CPU y memoria del contenedor | 0.00 % CPU, 60.46 MiB (0.78 %) | 0.58 % CPU, 660 MiB (8.48 %) |

El crecimiento del tamaño de PostgreSQL (12 MB en el 4.1 y 19 MB aquí) corresponde a los índices creados y a las pruebas de inserción realizadas.

### Tablero propuesto (maqueta)

| Indicador | Unidad | Valor observado |
|---|---|---|
| Disponibilidad del servicio | Up / Down | Up en ambos contenedores (`docker ps`) |
| Latencia de una consulta de referencia (cliente 101, con índice) | ms | PostgreSQL 0.371 ms, MongoDB 2 ms |
| Throughput | operaciones por segundo | No calculado: requiere dos muestras separadas en el tiempo (se registraron los contadores acumulados) |
| Conexiones activas | número y % del máximo | PostgreSQL 1 (1 %), MongoDB 3 activas de 11 |
| Uso de CPU del contenedor | % | 0.00 % y 0.58 % |
| Uso de memoria del contenedor | MiB y % | 60.46 MiB (0.78 %) y 660 MiB (8.48 %) |
| Tamaño de la base | MB | PostgreSQL 19 MB, MongoDB 3.9 MB totales |
| Consultas lentas o bloqueos | cantidad | 1 consulta lenta simulada en cada motor (ver incidente) |
| Estado del último respaldo | OK / FALLÓ | OK (`codigo=0`, laboratorio 4.7) |

La latencia p95 no se calculó, porque requiere una serie de mediciones; un tablero real la obtendría de los registros del motor o de un exporter.

### Alertas definidas

| Alerta | Umbral | Duración | Severidad | Acción sugerida |
|---|---|---|---|---|
| Servicio no disponible | El contenedor no responde | 1 min | Crítica | `docker ps`, `docker logs`, `docker start` |
| Conexiones cerca del máximo | Más del 80 % de `max_connections` (80 de 100) | 5 min | Alta | Revisar `pg_stat_activity`, cerrar sesiones inactivas y revisar el pool de la aplicación |
| Consulta lenta o bloqueo | Consulta activa por más de 30 s, o espera por Lock por más de 60 s | 1 min | Media | Identificar el `pid`/`opid`, revisar el plan y cancelar si hace falta |

### Simulación y diagnóstico de una consulta lenta

**PostgreSQL.** En la Terminal 1 se ejecutó `SELECT pg_sleep(40);` para simular una consulta lenta. Desde la Terminal 2 se consultó `pg_stat_activity` y apareció el `pid 221`, `state = active`, `wait_event_type = Timeout` (el motor espera por el temporizador de `pg_sleep`), con `SELECT pg_sleep(40);` como consulta. Se mitigó con `SELECT pg_cancel_backend(221);`, que devolvió `t`, y la Terminal 1 mostró `ERROR: canceling statement due to user request`.

**MongoDB.** Se ejecutó `db.Ventas.find({ $where: "sleep(100) || true" }).limit(100)`, que tarda varios segundos porque duerme 100 ms por documento. Con `db.currentOp({ active: true, ns: "BDventas.Ventas" })` se identificó la operación (`opid: 14733`, comando `find` con el filtro `$where`) y se mitigó con `db.killOp(14733)`, que respondió `ok: 1`.

### Reporte de incidente

| Paso | Registro |
|---|---|
| 1. Impacto, inicio y alcance | Consulta de larga duración simulada, una en cada motor, durante el laboratorio. Alcance: una sesión por motor; la CPU de los contenedores se mantuvo por debajo del 1 % |
| 2. Disponibilidad y recursos | `docker ps` mostró ambos contenedores en Up; `docker stats`: CPU 0.00 % y 0.58 %, memoria 0.78 % y 8.48 % |
| 3. Sesiones o consultas anómalas | PostgreSQL: `pid 221` ejecutando `pg_sleep(40)`. MongoDB: `opid 14733` con `$where` y `sleep(100)` |
| 4. Cambios recientes | Se habían creado dos índices en cada motor (laboratorio 4.3); no se relacionan con el incidente simulado |
| 5. Reproducción controlada | Se repitió con `pg_sleep` y con `$where`/`sleep` en el mismo entorno de laboratorio |
| 6. Mitigación y causa raíz | Se canceló la consulta (`pg_cancel_backend`) y se terminó la operación (`killOp`). Causa raíz: consulta lenta provocada de manera deliberada; en un caso real se revisaría su plan para buscar índices o reescritura |

<details><summary>Capturas del laboratorio 4.6</summary>

![PostgreSQL: tamaño de la base](img_PracticaIV/Lab-4_6/pg/tama%C3%B1o_bd.png)

![PostgreSQL: tamaño de la tabla con índices](img_PracticaIV/Lab-4_6/pg/tabla_index.png)

![PostgreSQL: conexiones actuales](img_PracticaIV/Lab-4_6/pg/conexiones.png)

![PostgreSQL: max_connections](img_PracticaIV/Lab-4_6/pg/max_conexiones.png)

![PostgreSQL: pg_stat_database](img_PracticaIV/Lab-4_6/pg/tablita.png)

![PostgreSQL: consultas activas](img_PracticaIV/Lab-4_6/pg/pid.png)

![PostgreSQL: consulta lenta y pg_cancel_backend](img_PracticaIV/Lab-4_6/pg/pg_cancel.png)

![PostgreSQL: consulta cancelada](img_PracticaIV/Lab-4_6/pg/canceling-statement.png)

![MongoDB: db.stats()](img_PracticaIV/Lab-4_6/mongodb/stats.png)

![MongoDB: connections](img_PracticaIV/Lab-4_6/mongodb/connections.png)

![MongoDB: opcounters](img_PracticaIV/Lab-4_6/mongodb/counters.png)

![MongoDB: currentOp](img_PracticaIV/Lab-4_6/mongodb/op.png)

![MongoDB: consulta lenta con $where](img_PracticaIV/Lab-4_6/mongodb/sleep.png)

![MongoDB: currentOp y killOp](img_PracticaIV/Lab-4_6/mongodb/kill-op.png)

![docker stats de ambos contenedores](img_PracticaIV/Lab-4_6/docker-stats.png)


</details>

---

## Laboratorio 4.7: Automatización segura

**Objetivo.** Crear un script de respaldo para cada motor, registrar cada ejecución, comprobar que el respaldo se puede restaurar en una base de prueba y definir una alerta.

### Scripts

| Archivo | Qué hace |
|---|---|
| `backup_postgres.ps1` | Ejecuta `pg_dump -Fc` dentro del contenedor, copia el `.dump` a la carpeta `backups` y agrega una línea a `backups\respaldos.log` con fecha, archivo, código de salida, duración y tamaño. Muestra una alerta en rojo si el código es distinto de 0 |
| `backup_mongo.ps1` | Hace lo mismo con `mongodump --gzip --archive` sobre `BDventas`. La contraseña **no está escrita en el script**: se lee de la variable de entorno `MONGO_PASS` de la sesión |

Se ejecutaron manualmente con `powershell -ExecutionPolicy Bypass -File .\backup_postgres.ps1` y `.\backup_mongo.ps1`. Los archivos `.dump` y `.archive` se excluyen del repositorio con `.gitignore`; el registro `respaldos.log` sí se incluye como evidencia.

### Registro de respaldos

| Motor | Archivo | Código de salida | Duración | Tamaño | Ubicación |
|---|---|---|---|---|---|
| PostgreSQL | `bdventas_20261218_000932.dump` | 0 | 0.59 s | 651,752 B (aprox. 652 kB) | `backups\` |
| MongoDB | `bdventas_mongo_20261218_001245.archive` | 0 | 0.48 s | 833,986 B (aprox. 834 kB) | `backups\` |

En MongoDB, `mongodump` informó `done dumping BDventas.Ventas (50000 documents)`.

### Restauración de prueba

| Motor | Procedimiento | Resultado |
|---|---|---|
| PostgreSQL | Se restauró el `.dump` en la base `bdventas_restore` con `pg_restore` y se contó con `SELECT COUNT(*) FROM ventas;` | **50000** registros. (El `CREATE DATABASE` marcó que la base ya existía porque se había creado en un intento anterior; no afectó el resultado.) |
| MongoDB | `mongorestore --gzip --archive=... --nsFrom="BDventas.*" --nsTo="BDventas_restore.*"` | `finished restoring BDventas_restore.Ventas (50000 documents, 0 failures)`, con los índices `idcliente_1` y `estado_1_fecha_venta_-1` restaurados desde los metadatos. `countDocuments()` devolvió **50000** |

La restauración se hizo en bases con otro nombre para no tocar las bases originales.

### Alertas de respaldo

| Alerta | Condición | Umbral | Severidad | Acción |
|---|---|---|---|---|
| Fallo de respaldo | `codigo` distinto de 0 en `respaldos.log` | Cualquier ejecución fallida | Alta | Revisar `docker logs`, el espacio en disco y repetir el respaldo |
| Poco espacio libre | Disco con menos de 15 % libre | 15 % | Alta | Borrar respaldos antiguos o moverlos a otro disco |

Los scripts ya implementan la parte automática de la primera alerta (mensaje **ALERTA** en rojo cuando falla el respaldo).

**Conclusión 4.7.** Un respaldo solo es útil si se comprueba que se puede restaurar. Ambos respaldos se restauraron con el total de registros original y con sus índices (en MongoDB).

<details><summary>Capturas del laboratorio 4.7</summary>

![Contenedores en ejecución](img_PracticaIV/Lab-4_7/docker%20ps.png)

![Respaldo de PostgreSQL](img_PracticaIV/Lab-4_7/pg/backup_pg.png)

![Restauración de PostgreSQL y conteo](img_PracticaIV/Lab-4_7/pg/restore_pg.png)

![Respaldo de MongoDB](img_PracticaIV/Lab-4_7/mongodb/backup_mdb.png)

![Restauración de MongoDB y conteo](img_PracticaIV/Lab-4_7/mongodb/restore_mdb.png)


</details>

---

## Conclusiones generales

1. **El diagnóstico se hace con evidencia.** En los dos motores, los planes de ejecución mostraron de inmediato el problema (recorridos completos) y descartaron los recursos como causa.
2. **Los índices cambian el trabajo del motor, no solo el tiempo.** El número de registros examinados bajó de 50,000 a prácticamente los devueltos; el tiempo mejoró entre 10 y 58 veces en consultas selectivas, y mucho menos cuando el filtro devuelve una fracción grande de la tabla.
3. **Los índices tienen costo.** Ocupan espacio y hacen más lentas las escrituras (en PostgreSQL, +45 % al insertar 20,000 filas con dos índices adicionales). Por eso se propone un conjunto mínimo de dos índices.
4. **La concurrencia requiere disciplina.** Los bloqueos son normales; los deadlocks se evitan con orden consistente de acceso y transacciones cortas, y las operaciones atómicas como `$inc` evitan pérdida de actualizaciones.
5. **Operar es monitorear y respaldar.** Un tablero con pocas métricas bien elegidas, alertas con umbral y acción, y respaldos restaurables forman la base de una administración confiable.

## Limitaciones

- Las mediciones se tomaron de una o dos ejecuciones por prueba, en un equipo personal con Docker. Los tiempos varían entre corridas (por ejemplo, la consulta por cliente en PostgreSQL marcó 3.67 ms en caliente y 21.5 ms en frío), por lo que las comparaciones son indicativas.
- Las dos bases no tienen exactamente la misma distribución de datos, y las cifras entre motores no son directamente comparables.
- No se calcularon percentiles (p95) ni operaciones por segundo, que requieren series de mediciones.