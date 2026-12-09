const http = require("http");
const WebSocket = require("ws");
const dgram = require("dgram");

const PORT = Number(process.env.PORT) || 8080;
const XASH_HOST = "127.0.0.1";
const XASH_PORT = Number(process.env.XASH_PORT) || 27015;
const OOB_MARKER = Buffer.from([0xff, 0xff, 0xff, 0xff]);

const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end(`OK - jogadores conectados: ${wss.clients.size}\n`);
});

const wss = new WebSocket.Server({ server });

wss.on("connection", (ws) => {
  const udp = dgram.createSocket("udp4");
  let headerLen = null;     // Detectado uma unica vez (0 = UDP puro, 6 = [IP][Porta])
  let clientHeader = null;  // Guarda os bytes exatos do cabecalho para devolver ao cliente
  let closed = false;
  let rxLogged = false;
  let txLogged = false;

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

  // Resposta do xashds -> devolve ao navegador mantendo o formato original do cliente
  udp.on("message", (msg) => {
    if (closed || ws.readyState !== WebSocket.OPEN) return;
    if (!txLogged) {
      txLogged = true;
      console.log(`Resposta do xashds recebida (${msg.length} bytes) -> enviando ao navegador`);
    }
    if (headerLen && clientHeader) {
      ws.send(Buffer.concat([clientHeader, msg]));
    } else {
      ws.send(msg);
    }
  });

  // Pacote do navegador -> detecta o formato uma vez e encaminha ao xashds
  ws.on("message", (data) => {
    if (closed) return;
    const buf = Buffer.isBuffer(data) ? data : Buffer.from(data);
    if (buf.length === 0) return;

    if (headerLen === null) {
      const idx = buf.indexOf(OOB_MARKER);
      if (idx === -1) return;
      headerLen = idx;
      console.log(`Formato detectado: cabecalho de ${headerLen} bytes (hex: ${buf.subarray(0, Math.min(12, buf.length)).toString("hex")})`);
    }

    if (buf.length <= headerLen) return;

    if (headerLen > 0) {
      clientHeader = buf.subarray(0, headerLen);
    }

    const payload = buf.subarray(headerLen);
    if (!rxLogged) {
      rxLogged = true;
      console.log(`Primeiro pacote encaminhado ao xashds (${payload.length} bytes)`);
    }
    udp.send(payload, XASH_PORT, XASH_HOST);
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`escutando em :${PORT} -> encaminhando para ${XASH_HOST}:${XASH_PORT}`);
});
