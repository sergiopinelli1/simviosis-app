#!/bin/sh
# Prueba el esquema en un Postgres local (PGHOST/PGPORT/PGUSER del entorno).
set -e
cd "$(dirname "$0")"
P="psql -v ON_ERROR_STOP=1 -q -X"
$P -c "drop database if exists simviosis_test" -c "create database simviosis_test" postgres >/dev/null
for f in auth_mock.sql ../schema.sql test.sql; do $P -d simviosis_test -f "$f" >/dev/null; done
echo "TODAS LAS PRUEBAS PASARON"
