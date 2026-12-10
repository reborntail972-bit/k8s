FROM mcr.microsoft.com/mssql/server:2017-latest

# ACCEPT_EULA reste dans l'image : c'est une constante, pas un secret.
ENV ACCEPT_EULA=Y

# SA_PASSWORD n'est volontairement PAS defini ici. Le mot de passe doit etre
# fourni au demarrage du conteneur :
#   - en local       : via docker-compose (environment / fichier .env)
#   - sur Kubernetes : via un Secret monte en variable d'environnement
# Coder le mot de passe dans l'image le rendrait lisible par quiconque fait un
# "docker history" sur l'image, et rendrait le Secret Kubernetes inutile.

WORKDIR /usr/src/app
COPY entrypoint.sh entrypoint.sh
COPY SqlCmdStartup.sh SqlCmdStartup.sh
COPY SqlCmdScript.sql SqlCmdScript.sql
RUN chmod +x ./entrypoint.sh ./SqlCmdStartup.sh

EXPOSE 1433

CMD ["/bin/bash", "./entrypoint.sh"]
