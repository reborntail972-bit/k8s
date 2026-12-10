#!/bin/bash
# Lance le seed en tache de fond puis demarre le moteur SQL Server au premier plan.
# sqlservr doit rester le processus principal du conteneur pour que les signaux
# d'arret de Kubernetes (SIGTERM) lui parviennent et que l'arret soit propre.
./SqlCmdStartup.sh &
exec /opt/mssql/bin/sqlservr
