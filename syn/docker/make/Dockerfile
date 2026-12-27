# Windows: make -C syn runs the scripts of synthesis and layout in this container (see syn/windows.mk).  They are bash and
# need Linux; the containers of the tools they start themselves, through the Docker engine of Docker Desktop.
FROM docker:29-cli AS cli
FROM debian:trixie-slim
COPY --from=cli /usr/local/bin/docker /usr/local/bin/docker
RUN apt-get update && apt-get install -y --no-install-recommends make g++ python3 && rm -rf /var/lib/apt/lists/*
ENV PYTHONUNBUFFERED=1
