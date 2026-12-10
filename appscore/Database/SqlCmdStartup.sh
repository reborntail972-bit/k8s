#!/bin/bash
# Initialisation de la base dotnetgigs.
#
# Modifications par rapport a la version d'origine (uniquement de la config) :
#   1. Le mot de passe n'est plus code en dur : il est lu dans SA_PASSWORD, ce qui
#      permet de l'injecter depuis un Secret Kubernetes.
#   2. On attend que SQL Server reponde reellement au lieu d'un "sleep 25" fixe,
#      qui echouait sur une machine lente ou chargee.
#   3. Le seed est idempotent : avec un volume persistant (StatefulSet), un
#      redemarrage du pod ne doit pas rejouer les CREATE DATABASE et echouer.
set -u

PASSWORD="${SA_PASSWORD:?SA_PASSWORD doit etre defini}"
SQLCMD=/opt/mssql-tools/bin/sqlcmd

# --- 1. Attente de la disponibilite du moteur (2 min max) --------------------
echo "[seed] attente de SQL Server..."
READY=0
for _ in $(seq 1 60); do
  if "$SQLCMD" -S localhost -U sa -P "$PASSWORD" -Q "SELECT 1" >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 2
done

if [ "$READY" -ne 1 ]; then
  echo "[seed] ERREUR : SQL Server n'a pas repondu dans le delai imparti" >&2
  exit 1
fi

# --- 2. Idempotence ----------------------------------------------------------
EXISTING=$("$SQLCMD" -S localhost -U sa -P "$PASSWORD" -h -1 -W \
  -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name IN ('dotnetgigs.applicants','dotnetgigs.jobs')" \
  2>/dev/null | tr -d '[:space:]')

if [ "$EXISTING" = "2" ]; then
  echo "[seed] les bases existent deja, seed ignore"
  exit 0
fi

# --- 3. Seed -----------------------------------------------------------------
echo "[seed] application de SqlCmdScript.sql"
"$SQLCMD" -S localhost -U sa -P "$PASSWORD" -d master -i SqlCmdScript.sql
echo "[seed] termine"
