FROM debian:bookworm-slim
# Docker Desktop's clock can lag after sleep. Package signatures are still checked.
RUN apt-get -o Acquire::Check-Date=false update && apt-get install -y --no-install-recommends curl iproute2 nftables perl lsof procps psmisc python3 openssl dnsutils ca-certificates iputils-ping sudo && rm -rf /var/lib/apt/lists/*
