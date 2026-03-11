FROM debian:bookworm-slim

RUN apt-get update && \
    apt-get install -y --no-install-recommends curl ca-certificates && \
    curl -fsSL https://openfang.sh/install | sh && \
    apt-get purge -y curl && \
    apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*

RUN groupadd -r openfang --gid=1000 && \
    useradd -r -g openfang --uid=1000 --home-dir=/home/openfang --shell=/bin/bash openfang && \
    mkdir -p /data /home/openfang && \
    chown -R openfang:openfang /data /home/openfang

USER openfang
WORKDIR /home/openfang

EXPOSE 4200

ENTRYPOINT ["openfang"]
