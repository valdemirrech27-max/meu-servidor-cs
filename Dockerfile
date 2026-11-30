FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

# 1. Dependencias essenciais e bibliotecas de compilacao
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates python3 nodejs npm libc6 libstdc++6 libgcc-s1 \
    coreutils iproute2 unzip wget tar xz-utils file git g++ cmake make \
    libsdl2-dev libgl1-mesa-dev libx11-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /server

# 2. Baixa e organiza o motor oficial Xash3D FWGS Linux (64-bit)
RUN python3 -c 'import json, urllib.request; \
req = urllib.request.Request("https://api.github.com/repos/FWGS/xash3d-fwgs/releases", headers={"User-Agent": "DockerBuild"}); \
releases = json.loads(urllib.request.urlopen(req).read().decode()); \
assets = [a["browser_download_url"] for r in releases for a in r.get("assets", []) if "linux" in a["name"].lower() and ("amd64" in a["name"].lower() or "x86_64" in a["name"].lower()) and a["name"].endswith(".tar.gz")]; \
ded = [u for u in assets if "dedicated" in u.lower()]; \
url = ded[0] if ded else assets[0]; \
print("Baixando Xash3D FWGS:", url); \
urllib.request.urlretrieve(url, "/tmp/xash.tar.gz")' \
    && tar -xzf /tmp/xash.tar.gz -C /server \
    && rm -f /tmp/xash.tar.gz \
    && LIBXASH=$(find /server -name "libxash.so" | head -n 1) \
    && if [ -n "$LIBXASH" ]; then \
         ENGINE_DIR=$(dirname "$LIBXASH"); \
         if [ "$ENGINE_DIR" != "/server" ]; then cp -rn "$ENGINE_DIR"/* /server/; fi; \
       fi \
    && for bin in xashds xash xash3d; do \
         FOUND_BIN=$(find /server -maxdepth 3 -name "$bin" -type f | head -n 1); \
         if [ ! -f /server/xashds ] && [ -n "$FOUND_BIN" ]; then cp "$FOUND_BIN" /server/xashds; fi; \
       done \
    && chmod +x /server/xashds

# 3. Extrai ZIP, organiza pastas (mesmo se o zip nao tiver subpasta cstrike/) e converte para minusculo
COPY parte*.zip /server/
RUN for f in /server/parte*.zip; do unzip -oq "$f"; rm -f "$f"; done \
    && CSTRIKE_DIR=$(find /server -maxdepth 3 -iname "cstrike" -type d | head -n 1) \
    && if [ -n "$CSTRIKE_DIR" ] && [ "$CSTRIKE_DIR" != "/server/cstrike" ]; then cp -rn "$CSTRIKE_DIR"/. /server/cstrike/; fi \
    && VALVE_DIR=$(find /server -maxdepth 3 -iname "valve" -type d | head -n 1) \
    && if [ -n "$VALVE_DIR" ] && [ "$VALVE_DIR" != "/server/valve" ]; then cp -rn "$VALVE_DIR"/. /server/valve/; fi \
    && mkdir -p /server/valve/dlls /server/cstrike/dlls /server/cstrike/maps \
    && for d in maps models sprites sound overviews gfx media resource dlls; do \
         if [ -d "/server/$d" ]; then cp -rn "/server/$d"/. "/server/cstrike/$d/"; rm -rf "/server/$d"; fi; \
       done \
    && cp -n /server/*.wad /server/cstrike/ 2>/dev/null || true \
    && python3 -c 'import os; [os.rename(os.path.join(r, n), os.path.join(r, n.lower())) for base in ("/server/cstrike", "/server/valve") for r, d, f in os.walk(base, topdown=False) for n in f+d if n != n.lower()]' \
    && printf 'sv_lan 1\nhostname "CS 1.6 Web Server"\n' > /server/cstrike/server.cfg \
    && python3 -c "import struct; data=b'\x00'*16384; hdr=struct.pack('<4sII',b'WAD3',1,12+len(data)); entry=struct.pack('<IIIccH16s',12,len(data),len(data),b'B',b'\x00',0,b'CONCHARS'); open('/server/valve/gfx.wad','wb').write(hdr+data+entry)" \
    && cp -f /server/valve/gfx.wad /server/cstrike/gfx.wad

# 4. Compila APENAS a biblioteca do servidor (server / cs_amd64.so) com flags compativeis com GCC 11
RUN set -e; \
    HAS_64SO=0; \
    for so in /server/cstrike/dlls/*.so; do \
      if [ -f "$so" ] && file "$so" | grep -q "x86-64"; then \
        cp -f "$so" /server/cstrike/dlls/cs_amd64.so; \
        cp -f "$so" /server/cstrike/dlls/cs.so; \
        HAS_64SO=1; \
        break; \
      fi; \
    done; \
    if [ "$HAS_64SO" -eq 0 ]; then \
      echo "Compilando somente a DLL do servidor (cs_amd64.so)..."; \
      git clone --depth 1 --recursive https://github.com/FWGS/cs16-client.git /tmp/cs16_src; \
      cd /tmp/cs16_src; \
      cmake -B build \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_CXX_STANDARD=11 \
        -DCMAKE_CXX_FLAGS="-fpermissive -w" \
        -DCMAKE_C_FLAGS="-w" \
        -DSERVER_ONLY=ON; \
      cmake --build build --target server -j1 || cmake --build build -j1; \
      BUILT_SO=$(find /tmp/cs16_src/build -name "*.so" | grep -E "server|cs" | head -n 1); \
      if [ -z "$BUILT_SO" ]; then echo "ERRO CRITICO: Nenhuma .so do servidor foi gerada."; exit 1; fi; \
      echo "DLL gerada com sucesso: $BUILT_SO"; \
      cp -f "$BUILT_SO" /server/cstrike/dlls/cs_amd64.so; \
      cp -f "$BUILT_SO" /server/cstrike/dlls/cs.so; \
      rm -rf /tmp/cs16_src; \
    fi

# 5. Proxy HTTP + WebSocket-UDP
RUN mkdir -p /server/proxy && cd /server/proxy && npm init -y && npm install ws
RUN cat << 'EOF' > /server/proxy/index.js
const { exec } = require("child_process");
const http = require("http");
const WebSocket = require("ws");
const dgram = require("dgram");

const PORT = Number(process.env.PORT) || 8080;
const activeNodePorts = new Set();
let cachedPorts = [27015];
let lastScan = 0;

function refreshPorts() {
  const now = Date.now();
  if (now - lastScan < 500) return;
  lastScan = now;

  exec("ss -uln", { encoding: "utf8" }, (err, out) => {
    if (err || !out) return;
    const found = new Set();
    for (const line of out.split("\n")) {
      const cols = line.trim().split(/\s+/);
      const localCol = cols[0] === "udp" ? cols[4] : cols[3];
      if (localCol) {
        const m = localCol.match(/:(\d+)$/);
        if (m) {
          const p = Number(m[1]);
          if (p > 1024 && !activeNodePorts.has(p)) {
            found.add(p);
          }
        }
      }
    }
    if (found.size) {
      const next = [...found];
      if (next.join(",") !== cachedPorts.join(",")) {
        console.log("Portas UDP do servidor Xash3D prontas:", next.join(","));
      }
      cachedPorts = next;
    }
  });
}

setInterval(refreshPorts, 2000);
refreshPorts();

const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain" });
  res.end("OK");
});

const wss = new WebSocket.Server({ server });

wss.on("connection", (ws) => {
  refreshPorts();
  const udp = dgram.createSocket("udp4");
  let myPort = 0;
  let prefix = null;
  let closed = false;

  const cleanup = () => {
    if (!closed) {
      closed = true;
      if (myPort) activeNodePorts.delete(myPort);
      try { udp.close(); } catch (e) {}
    }
  };

  udp.on("error", (err) => {
    console.error("Erro UDP:", err.message);
    cleanup();
  });

  udp.bind(0, () => {
    myPort = udp.address().port;
    activeNodePorts.add(myPort);
    console.log("Jogador conectando! Alvo UDP:", cachedPorts.join(","));
  });

  udp.on("message", (msg) => {
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(prefix ? Buffer.concat([prefix, msg]) : msg);
    }
  });

  ws.on("message", (data) => {
    const buf = Buffer.from(data);
    if (buf.length === 0) return;

    const idx = buf.indexOf(Buffer.from([0xff, 0xff, 0xff, 0xff]));
    if (idx > 0) {
      prefix = buf.slice(0, idx);
    }

    const payload = prefix && buf.length > prefix.length && buf.slice(0, prefix.length).equals(prefix)
      ? buf.slice(prefix.length)
      : buf;

    if (payload.length > 0 && !closed) {
      cachedPorts.forEach((p) => udp.send(payload, p, "127.0.0.1"));
    }
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log("Proxy escutando porta " + PORT);
});
EOF

# 6. Script de inicializacao com diagnostico de DLL/mapas e protecao contra CRLF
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
  stdbuf -oL -eL ./xashds -game cstrike -port 27015 +ip 0.0.0.0 +sv_lan 1 +map "$MAP_NAME" +maxplayers 16 -console 2>&1
  echo "=== xashds saiu com codigo $? ==="
  sleep 5
done
EOF

RUN sed -i 's/\r$//' /server/start.sh /server/proxy/index.js && chmod +x /server/start.sh

ENV LD_LIBRARY_PATH=/server:/server/valve/dlls:/server/cstrike/dlls
EXPOSE 8080
CMD ["/bin/sh", "/server/start.sh"]
