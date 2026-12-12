# Local Jenkins controller that can run this repo's Jenkinsfile (README: "Run the Jenkinsfile locally").
# Adds the Docker CLI (talks to the host's Docker through the mounted socket), Python and git.
FROM jenkins/jenkins:lts-jdk17

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends docker.io python3 python3-venv git \
 && rm -rf /var/lib/apt/lists/*
USER jenkins
