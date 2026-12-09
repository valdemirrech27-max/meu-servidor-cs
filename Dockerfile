# syntax=docker/dockerfile:1.4
# ------------------------------------------------------------------
# CS 1.6 no navegador — servidor dedicado Xash3D FWGS (32-bit) + proxy
# WebSocket->UDP, para rodar no Render (que só expõe HTTP/WebSocket).
#
# Arquivos esperados ao lado deste Dockerfile:
#   parte*.zip      -> conteúdo do jogo (pastas cstrike/ e valve/)
#   start.sh        -> inicia xashds + proxy
#   proxy/index.js  -> proxy WebSocket <-> UDP
#   extract.sh      -> extrai e organiza os zips
#   lowercase.py    -> nomes em minúsculo + arquivos mínimos
# ------------------------------------------------------------------
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

# Versão do ReGameDLL_CS (cs.so 32-bit open source). Lista de versões:
# https://github.com/rehlds/ReGameDLL_CS/releases
ARG REGAMEDLL_VERSION=5.30.0.814

# 1. Dependências. O servidor dedicado só precisa de toolchain 32-bit;
#    SDL2/freetype/fontconfig são coisa do cliente e foram removidos.
RUN dpkg --add-architecture i386 \
    && apt-get update && apt-get install -y --no-install-recommends \
       ca-certificates curl unzip file git python3 nodejs npm coreutils \
       make gcc g++ gcc-multilib g++-multilib \
       libc6:i386 libstdc++6:i386 libgcc-s1:i386 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /server

# 2. Compila o Xash3D FWGS dedicado (32-bit é o padrão do waf em x86_64).
#    Saída: game_launch/xash (launcher) + engine/libxash_ded.so + filesystem_stdio.so
#    Só 3 submódulos são necessários para o dedicado (testado); o --recursive
#    baixava openssl, glslang, gl4es etc. à toa e deixava o build lento.
RUN set -e; \
    git clone --depth 1 https://github.com/FWGS/xash3d-fwgs.git /tmp/xash_src; \
    cd /tmp/xash_src; \
    git submodule update --init 3rdparty/libbacktrace/libbacktrace 3rdparty/library_suffix 3rdparty/mbedtls/mbedtls; \
    python3 ./waf configure -T release --dedicated; \
    python3 ./waf build -j2; \
    find build -type f -name "*.so" -exec cp -f {} /server/ \; ; \
    EXE=$(find build -type f -perm -u+x \( -name "xash" -o -name "xashds" \) | head -n 1); \
    [ -n "$EXE" ] || { echo "ERRO CRITICO: executavel do Xash3D nao foi gerado."; exit 1; }; \
    cp -f "$EXE" /server/xashds; chmod +x /server/xashds; \
    file /server/xashds /server/libxash_ded.so; \
    file /server/libxash_ded.so | grep -q "32-bit" || { echo "ERRO CRITICO: engine nao e 32-bit."; exit 1; }; \
    cd /; rm -rf /tmp/xash_src

# 3. Extrai os ZIPs do jogo e organiza cstrike/ e valve/
COPY parte*.zip extract.sh lowercase.py /server/
RUN sed -i 's/\r$//' /server/extract.sh /server/lowercase.py \
    && sh /server/extract.sh \
    && python3 /server/lowercase.py \
    && rm -f /server/extract.sh /server/lowercase.py

# 4. Biblioteca de servidor do CS 1.6 (cs.so 32-bit) — ReGameDLL_CS.
#    Os zips de Windows só trazem mp.dll, que não roda no Linux.
#    Download direto do release (sem API do GitHub, sem limite de requisições).
RUN set -e; \
    curl -fL -o /tmp/regamedll.zip \
      "https://github.com/rehlds/ReGameDLL_CS/releases/download/${REGAMEDLL_VERSION}/regamedll-bin-${REGAMEDLL_VERSION}.zip"; \
    unzip -oq /tmp/regamedll.zip "bin/linux32/cstrike/dlls/cs.so" -d /tmp/regamedll; \
    mkdir -p /server/cstrike/dlls; \
    cp -f /tmp/regamedll/bin/linux32/cstrike/dlls/cs.so /server/cstrike/dlls/cs.so; \
    file /server/cstrike/dlls/cs.so | grep -q "32-bit" || { echo "ERRO CRITICO: cs.so nao e 32-bit."; exit 1; }; \
    rm -rf /tmp/regamedll /tmp/regamedll.zip

# 5. Configuração do servidor sempre aplicada (via +exec no start.sh)
RUN printf '%s\n' \
    'hostname "CS 1.6 Web Server"' \
    'sv_lan 1' \
    'sv_nat 0' \
    'sv_connect_max_per_ip 0' \
    'mp_timelimit 20' \
    'mp_autoteambalance 1' \
    'mp_freezetime 3' \
    'sv_cheats 0' \
    > /server/cstrike/xashweb.cfg

# 6. Proxy WebSocket -> UDP
COPY proxy/index.js /server/proxy/index.js
RUN cd /server/proxy && npm init -y >/dev/null && npm install --omit=dev ws@8

# 7. Inicialização
COPY start.sh /server/start.sh
RUN sed -i 's/\r$//' /server/start.sh /server/proxy/index.js && chmod +x /server/start.sh

ENV LD_LIBRARY_PATH=/server:/server/valve/dlls:/server/cstrike/dlls
ENV XASH_PORT=27015
EXPOSE 8080
CMD ["/bin/sh", "/server/start.sh"]
