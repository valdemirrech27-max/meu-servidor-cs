# syntax=docker/dockerfile:1.4
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

# 1. Dependências (CORRIGIDO: adicionadas bibliotecas de desenvolvimento de 32 bits)
# O Xash3D precisa de SDL2, freetype, etc. de 32 bits para compilar o servidor dedicado
RUN dpkg --add-architecture i386 \
    && apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates python3 nodejs npm \
    coreutils unzip wget tar xz-utils file git make pkg-config \
    gcc g++ gcc-multilib g++-multilib \
    libc6:i386 libstdc++6:i386 libgcc-s1:i386 \
    libsdl2-dev:i386 libfreetype-dev:i386 libfontconfig-dev:i386 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /server

# 2. Compila o Xash3D FWGS (dedicated server, 32-bit)
RUN set -e; \
    echo "Clonando e compilando Xash3D FWGS (32-bit dedicated)..."; \
    git clone --depth 1 --recursive --shallow-submodules https://github.com/FWGS/xash3d-fwgs.git /tmp/xash_src; \
    cd /tmp/xash_src; \
    # Garante que o pkg-config encontre as bibliotecas de 32 bits
    export PKG_CONFIG_PATH=/usr/lib/i386-linux-gnu/pkgconfig; \
    # --dedicated pode ser omitido se as libs estiverem corretas, mas mantemos para segurança
    python3 ./waf configure -T release --dedicated; \
    python3 ./waf build -j2; \
    find build -type f -name "*.so" -exec cp -f {} /server/ \; ; \
    EXE=$(find build -type f \( -name "xashds" -o -name "xash" -o -name "xash3d" \) | head -n 1); \
    if [ -z "$EXE" ]; then echo "ERRO CRITICO: executavel do Xash3D nao foi gerado."; exit 1; fi; \
    cp -f "$EXE" /server/xashds; \
    chmod +x /server/xashds; \
    file /server/xashds; \
    file /server/xashds | grep -q "32-bit" || { echo "ERRO CRITICO: engine nao e 32-bit."; exit 1; }; \
    cd /; rm -rf /tmp/xash_src

# 3. Extrai os ZIPs e organiza cstrike/valve (código original mantido, parece OK)
COPY parte*.zip /server/
RUN <<'EOF'
set -e
mkdir -p /server/extracted /server/valve/dlls /server/cstrike/dlls /server/cstrike/maps

for f in /server/parte*.zip; do
  unzip -oq "$f" -d /server/extracted || [ $? -eq 1 ]
  rm -f "$f"
done

CSTRIKE_DIR=$(find /server/extracted -maxdepth 4 -type d -iname "cstrike" | head -n 1)
VALVE_DIR=$(find /server/extracted -maxdepth 4 -type d -iname "valve" | head -n 1)

if [ -n "$CSTRIKE_DIR" ]; then
  cp -rn "$CSTRIKE_DIR"/. /server/cstrike/
else
  for d in maps models sprites sound overviews gfx media resource dlls; do
    FOUND_DIR=$(find /server/extracted -maxdepth 3 -type d -iname "$d" | head -n 1)
    if [ -n "$FOUND_DIR" ]; then
      mkdir -p "/server/cstrike/$d"
      cp -rn "$FOUND_DIR"/. "/server/cstrike/$d/"
    fi
  done
fi

if [ -n "$VALVE_DIR" ]; then
  cp -rn "$VALVE_DIR"/. /server/valve/
fi

find /server/extracted -iname "*.bsp" -exec cp -n {} /server/cstrike/maps/ \;
find /server/extracted -iname "*.wad" -exec cp -n {} /server/cstrike/ \;
rm -rf /server/extracted
EOF

# 3b. Converte nomes para minúsculo e cria arquivos essenciais (código original mantido)
RUN python3 - <<'PY'
import os, shutil, struct

for base in ("/server/cstrike", "/server/valve"):
    for root, dirs, files in os.walk(base, topdown=False):
        for n in files + dirs:
            low = n.lower()
            if n == low:
                continue
            src = os.path.join(root, n)
            dst = os.path.join(root, low)
            if os.path.isdir(src):
                if os.path.exists(dst):
                    shutil.copytree(src, dst, dirs_exist_ok=True)
                    shutil.rmtree(src)
                else:
                    os.rename(src, dst)
            else:
                os.replace(src, dst)

def ensure(path, content, binary=False):
    if os.path.exists(path):
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb" if binary else "w") as f:
        f.write(content)

# gfx.wad mínimo
data = b"\x00" * 16384
hdr = struct.pack("<4sII", b"WAD3", 1, 12 + len(data))
entry = struct.pack("<IIIBBH16s", 12, len(data), len(data), 0x42, 0, 0, b"CONCHARS")
wad = hdr + data + entry
ensure("/server/valve/gfx.wad", wad, True)
ensure("/server/cstrike/gfx.wad", wad, True)

ensure("/server/valve/liblist.gam",
       'game "Half-Life"\n'
       'gamedll "dlls\\hl.dll"\n'
       'gamedll_linux "dlls/hl.so"\n'
       'type "singleplayer_only"\n')

ensure("/server/cstrike/liblist.gam",
       'game "Counter-Strike"\n'
       'startmap "de_dust2"\n'
       'trainmap "de_dust2"\n'
       'mpentity "info_player_start"\n'
       'gamedll "dlls\\mp.dll"\n'
       'gamedll_linux "dlls/cs.so"\n'
       'type "multiplayer_only"\n')

ensure("/server/cstrike/server.cfg", 'sv_lan 1\nhostname "CS 1.6 Web Server"\n')
PY

# 4. Valida a DLL do servidor (cs.so 32-bit) - código original mantido
RUN <<'EOF'
set -e
SO=$(find /server/cstrike/dlls -maxdepth 1 -type f -name "*.so" | head -n 1)
if [ -z "$SO" ]; then
  echo "ERRO CRITICO: nenhuma DLL de servidor (.so) em cstrike/dlls."
  echo "Inclua o cs.so (Linux 32-bit) do CS 1.6 dentro dos arquivos parte*.zip."
  exit 1
fi
file "$SO"
file "$SO" | grep -q "32-bit" || { echo "ERRO CRITICO: $SO nao e 32-bit."; exit 1; }
if [ "$SO" != "/server/cstrike/dlls/cs.so" ]; then
  cp -f "$SO" /server/cstrike/dlls/cs.so
fi
EOF

# 5. Proxy HTTP + WebSocket -> UDP (CORRIGIDO: separado npm init e install para evitar falhas em cadeia)
RUN mkdir -p /server/proxy && cd /server/proxy && npm init -y
RUN cd /server/proxy && npm install ws@8

# Cria o index.js do proxy (conteúdo igual ao seu, mantido)
RUN cat << 'EOF' > /server/proxy/index.js
const http = require("http");
const WebSocket = require("ws");
const dgram = require("dgram");

const PORT = Number(process.env.PORT) || 8080;
const XASH_PORT = Number(process.env.XASH_PORT) || 27015;

const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain" });
  res.end("OK");
});

const wss = new WebSocket.Server({ server });

wss.on("connection", (ws) => {
  const udp = dgram.createSocket("udp4");
  let prefix = null;
  let closed = false;
  let txCount = 0;

  const cleanup = () => {
    if (closed) return;
    closed = true;
    try { udp.close(); } catch (e) {}
    try { ws.close(); } catch (e) {}
  };

  udp.on("error", (err) => {
    console.error("Erro UDP:", err.message);
    cleanup();
  });

  udp.bind(0, () => {
    console.log("Jogador conectando! Alvo UDP: 127.0.0.1:" + XASH_PORT);
  });

  udp.on("message", (msg, rinfo) => {
    if (txCount < 5) {
      txCount++;
      console.log("UDP de :" + rinfo.port + " (" + msg.length + "b)");
    }
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(prefix ? Buffer.concat([prefix, msg]) : msg);
    }
  });

  ws.on("message", (data) => {
    const buf = Buffer.from(data);
    if (buf.length === 0 || closed) return;

    const idx = buf.indexOf(Buffer.from([0xff, 0xff, 0xff, 0xff]));
    if (idx > 0) {
      prefix = buf.slice(0, idx);
    }

    const payload = prefix && buf.length > prefix.length && buf.slice(0, prefix.length).equals(prefix)
      ? buf.slice(prefix.length)
      : buf;

    if (payload.length > 0) {
      udp.send(payload, XASH_PORT, "127.0.0.1");
    }
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log("Proxy escutando porta " + PORT);
});
EOF

# 6. Script de inicialização (mantido)
RUN cat << 'EOF' > /server/start.sh
#!/bin/sh
cd /server

echo "=== Conteudo de /server/cstrike/dlls ==="
ls -la /server/cstrike/dlls
echo "=== Mapas disponiveis em /server/cstrike/maps ==="
ls -la /server/cstrike/maps | head -n 15

MAP_NAME="de_dust2"
if [ ! -f "/server/cstrike/maps/de_dust2.bsp" ]; then
  FIRST_BSP=$(find /server/cstrike/maps -maxdepth 1 -name "*.bsp" | head -n 1)
  if [ -n "$FIRST_BSP" ]; then
    MAP_NAME=$(basename "$FIRST_BSP" .bsp)
  fi
fi

echo "=== Iniciando proxy e servidor no mapa: $MAP_NAME ==="
node /server/proxy/index.js &
sleep 1

while true; do
  echo "=== Iniciando servidor CS 1.6 (xashds) ==="
  ./xashds -game cstrike -port 27015 +ip 0.0.0.0 +sv_lan 1 +map "$MAP_NAME" +maxplayers 16 -console 2>&1
  echo "=== xashds saiu com codigo $? ==="
  sleep 5
done
EOF

RUN sed -i 's/\r$//' /server/start.sh /server/proxy/index.js && chmod +x /server/start.sh

ENV LD_LIBRARY_PATH=/server:/server/valve/dlls:/server/cstrike/dlls
EXPOSE 8080
CMD ["/bin/sh", "/server/start.sh"]
