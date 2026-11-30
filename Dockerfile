FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

# 1. Dependencias essenciais e ferramentas de build para o waf
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates python3 nodejs npm libc6 libstdc++6 libgcc-s1 \
    coreutils iproute2 unzip wget tar xz-utils file git g++ make pkg-config \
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

# 3. Extrai ZIPs, organiza cstrike/valve, garante mapas em cstrike/maps e converte tudo para minusculo
COPY parte*.zip /server/
RUN mkdir -p /server/extracted /server/valve/dlls /server/cstrike/dlls /server/cstrike/maps \
    && for f in /server/parte*.zip; do unzip -oq "$f" -d /server/extracted; rm -f "$f"; done \
    && CSTRIKE_DIR=$(find /server/extracted -maxdepth 4 -iname "cstrike" -type d | head -n 1) \
    && if [ -n "$CSTRIKE_DIR" ]; then cp -rn "$CSTRIKE_DIR"/. /server/cstrike/; fi \
    && VALVE_DIR=$(find /server/extracted -maxdepth 4 -iname "valve" -type d | head -n 1) \
    && if [ -n "$VALVE_DIR" ]; then cp -rn "$VALVE_DIR"/. /server/valve/; fi \
    && for d in maps models sprites sound overviews gfx media resource dlls; do \
         FOUND_DIR=$(find /server/extracted -maxdepth 3 -iname "$d" -type d | head -n 1); \
         if [ -n "$FOUND_DIR" ]; then cp -rn "$FOUND_DIR"/. "/server/cstrike/$d/"; fi; \
       done \
    && find /server/extracted -iname "*.bsp" -exec cp -n {} /server/cstrike/maps/ \; \
    && find /server/extracted -iname "*.wad" -exec cp -n {} /server/cstrike/ \; \
    && rm -rf /server/extracted \
    && python3 -c 'import os; [os.rename(os.path.join(r, n), os.path.join(r, n.lower())) for base in ("/server/cstrike", "/server/valve") for r, d, f in os.walk(base, topdown=False) for n in f+d if n != n.lower()]' \
    && printf 'sv_lan 1\nhostname "CS 1.6 Web Server"\n' > /server/cstrike/server.cfg \
    && python3 -c "import struct; data=b'\x00'*16384; hdr=struct.pack('<4sII',b'WAD3',1,12+len(data)); entry=struct.pack('<IIIccH16s',12,len(data),len(data),b'B',b'\x00',0,b'CONCHARS'); open('/server/valve/gfx.wad','wb').write(hdr+data+entry)" \
    && cp -f /server/valve/gfx.wad /server/cstrike/gfx.wad

# 4. Compila somente a biblioteca dedicada do servidor (cs_amd64.so) usando waf com -j1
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
      echo "Compilando cs_amd64.so nativo via waf (--dedicated -j1)..."; \
      git clone --depth 1 --recursive https://github.com/FWGS/cs16-client.git /tmp/cs16_src; \
      cd /tmp/cs16_src; \
      (python3 ./waf configure --dedicated -T release || python3 ./waf configure -T release); \
      (python3 ./waf build --targets=server -j1 || python3 ./waf build -j1); \
      BUILT_SO=$(find /tmp/cs16_src -name "cs*.so" -o -name "server*.so" | head -n 1); \
      if [ -z "$BUILT_SO" ]; then echo "ERRO CRITICO: cs_amd64.so nao foi gerada."; exit 1; fi; \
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
      for (const col of [cols[3], cols[4]]) {
        if (col) {
          const m = col.match(/:(\d+)$/);
          if (m) {
            const p = Number(m[1]);
            if (p > 1024 && !activeNodePorts.has(p)) {
              found.add(p);
            }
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
  let txCount = 0;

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

  udp.on("message", (msg, rinfo) => {
    if (txCount < 5) {
      txCount++;
      console.log("TX UDP de :" + rinfo.port + " (" + msg.length + "b)");
    }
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

# 6. Script de inicializacao usando -port 27015 e protegido contra CRLF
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
