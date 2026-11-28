FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive

# 1. Dependencias essenciais em uma unica camada
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates python3 nodejs npm libc6 libstdc++6 libgcc-s1 coreutils iproute2 unzip wget tar \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /server

# 2. Busca e baixa automaticamente a release Linux 64-bit mais recente do Xash3D FWGS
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

# 3. Extracao dos pacotes, organizacao de pastas e garantia de .so 64-bit
COPY parte*.zip /server/
RUN for f in /server/parte*.zip; do unzip -oq "$f"; rm -f "$f"; done \
    && CSTRIKE_DIR=$(find /server -maxdepth 3 -name cstrike -type d | head -n 1) \
    && if [ -n "$CSTRIKE_DIR" ] && [ "$CSTRIKE_DIR" != "/server/cstrike" ]; then cp -rn "$CSTRIKE_DIR" /server/; fi \
    && VALVE_DIR=$(find /server -maxdepth 3 -name valve -type d | head -n 1) \
    && if [ -n "$VALVE_DIR" ] && [ "$VALVE_DIR" != "/server/valve" ]; then cp -rn "$VALVE_DIR" /server/; fi \
    && mkdir -p /server/valve/dlls /server/cstrike/dlls \
    && if [ ! -f /server/cstrike/dlls/cs_amd64.so ]; then \
         EXISTING_SO=$(find /server/cstrike/dlls /server/valve/dlls -name "*.so" | head -n 1); \
         if [ -n "$EXISTING_SO" ]; then ln -sf "$EXISTING_SO" /server/cstrike/dlls/cs_amd64.so; fi; \
       fi \
    && printf 'sv_lan 1\nport 27015\nhostname "CS 1.6 Web Server"\n' > /server/cstrike/server.cfg \
    && python3 -c "import struct; data=b'\x00'*16384; hdr=struct.pack('<4sII',b'WAD3',1,12+len(data)); entry=struct.pack('<IIIccH16s',12,len(data),len(data),b'B',b'\x00',0,b'CONCHARS'); open('/server/valve/gfx.wad','wb').write(hdr+data+entry)" \
    && cp -f /server/valve/gfx.wad /server/cstrike/gfx.wad

# 4. Proxy HTTP + WebSocket-UDP lendo a coluna correta (cols[4]) do ss -uln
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
        console.log("Portas UDP do xashds detectadas:", next.join(","));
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
    console.log("Cliente WS conectado! Portas alvo UDP:", cachedPorts.join(","));
  });

  udp.on("message", (msg, rinfo) => {
    console.log("TX UDP de :" + rinfo.port + " (" + msg.length + "b)");
    if (ws.readyState === WebSocket.OPEN) {
      ws.send(prefix ? Buffer.concat([prefix, msg]) : msg);
    }
  });

  ws.on("message", (data) => {
    refreshPorts();
    const buf = Buffer.from(data);
    const idx = buf.indexOf(Buffer.from([0xff, 0xff, 0xff, 0xff]));
    const payload = idx > 0 ? buf.slice(idx) : (idx === 0 ? buf : null);
    if (idx > 0) prefix = buf.slice(0, idx);
    if (payload && !closed) {
      cachedPorts.forEach((p) => udp.send(payload, p, "127.0.0.1"));
    }
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log("Proxy listening on 0.0.0.0:" + PORT);
});
EOF

# 5. Script de inicializacao usando +port 27015 e protegido contra CRLF
RUN cat << 'EOF' > /server/start.sh
#!/bin/sh
cd /server
echo "=== Arquivos em /server/cstrike/dlls ==="
ls -la /server/cstrike/dlls

node /server/proxy/index.js &
sleep 1

while true; do
  echo "=== Iniciando xashds ==="
  stdbuf -oL -eL ./xashds -game cstrike +ip 0.0.0.0 +port 27015 +clientport 27005 +sv_lan 1 +map de_dust2 +maxplayers 16 -console 2>&1
  echo "=== xashds saiu com codigo $? ==="
  sleep 5
done
EOF

RUN sed -i 's/\r$//' /server/start.sh /server/proxy/index.js && chmod +x /server/start.sh

ENV LD_LIBRARY_PATH=/server:/server/valve/dlls:/server/cstrike/dlls
EXPOSE 8080
CMD ["/bin/sh", "/server/start.sh"]
