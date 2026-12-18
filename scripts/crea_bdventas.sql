CREATE DATABASE bdventas;
\c bdventas

CREATE TABLE Ventas (
  id SERIAL PRIMARY KEY,
  idcliente INT NOT NULL,
  fecha_venta DATE NOT NULL,
  importe NUMERIC(10, 2) NOT NULL,
  estado VARCHAR(15) NOT NULL CHECK (estado IN ('Pagada', 'Pendiente')),
  ciudad VARCHAR(30) NOT NULL CHECK (ciudad IN ('Culiacan', 'Los Mochis', 'Guasave', 'Guamuchil', 'Mazatlan'))
);

INSERT INTO Ventas (idcliente, fecha_venta, importe, estado, ciudad)
SELECT
  floor(random() * 2000 + 1)::INT,
  DATE '2025-01-01' + floor(random() * 699)::INT,
  round((random() * 14950 + 50)::NUMERIC, 2),
  (ARRAY['Pagada', 'Pendiente'])[floor(random() * 2 + 1)::INT],
  (ARRAY['Culiacan', 'Los Mochis', 'Guasave', 'Guamuchil', 'Mazatlan'])[floor(random() * 5 + 1)::INT]
FROM generate_series(1, 50000);

SELECT ciudad, COUNT(*) AS total_ventas FROM Ventas GROUP BY ciudad;