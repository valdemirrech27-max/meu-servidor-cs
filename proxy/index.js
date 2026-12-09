const http = require("http");
const WebSocket = require("ws");
const dgram = require("dgram");

const PORT = Number(process.env.PORT) || 8080;
const XASH_HOST = "127.0.0.1";
const XASH_PORT = Number(process.env.XASH_PORT) || 27015;

const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end(`OK - jogadores conectados: ${wss.clients.size}\n`);
});

const wss = new WebSocket.Server({ server });

wss.on("connection", (ws) => {
  const udp = dgram.createSocket("udp4");
  let clientHeader = null; // 6 bytes: [IPv4 (4 bytes)][Porta (2 bytes)]
  let closed = false;

  const cleanup = () => {
    if (!closed) {
      closed = true;
      try { udp.close(); } catch (e) {}
    }
  };

  udp.on("error", (err) => {
    console.error("Erro socket UDP:", err.message);
    cleanup();
  });

  udp.bind(0, "127.0.0.1", () => {
    const localPort = udp.address().port;
    console.log(`Jogador conectado (porta local :${localPort} -> ${XASH_HOST}:${XASH_PORT})`);
  });

  // Resposta do xashds -> devolve ao navegador com o cabeçalho de 6 bytes
  udp.on("message", (msg) => {
    if (!closed && clientHeader && ws.readyState === WebSocket.OPEN) {
      ws.send(Buffer.concat([clientHeader, msg]));
    }
  });

  // Pacote do navegador -> remove os 6 bytes de cabeçalho e envia ao xashds
  ws.on("message", (data) => {
    const buf = Buffer.from(data);
    if (buf.length <= 6 || closed) return;

    clientHeader = buf.subarray(0, 6);
    const payload = buf.subarray(6);
    udp.send(payload, XASH_PORT, XASH_HOST);
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`escutando em :${PORT} -> encaminhando para ${XASH_HOST}:${XASH_PORT}`);
});
