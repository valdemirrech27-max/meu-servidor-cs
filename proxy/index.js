const http = require("http");
const WebSocket = require("ws");
const dgram = require("dgram");

const PORT = Number(process.env.PORT) || 8080;
const XASH_HOST = "127.0.0.1";
const XASH_PORT = Number(process.env.XASH_PORT) || 27015;
const PORT_CMD = Buffer.from([0xff, 0xff, 0xff, 0xff, 0x70, 0x6f, 0x72, 0x74]);

const server = http.createServer((req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end(`OK - jogadores conectados: ${wss.clients.size}\n`);
});

const wss = new WebSocket.Server({ server });

wss.on("connection", (ws) => {
  const udp = dgram.createSocket("udp4");
  let clientHeader = null; // 6 bytes: [IP 4 bytes][Porta 2 bytes]
  let closed = false;
  let rxCount = 0;
  let txCount = 0;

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
    if (closed || !clientHeader || ws.readyState !== WebSocket.OPEN) return;
    if (txCount < 3) {
      txCount++;
      console.log(`TX xashds -> navegador (${msg.length} bytes)`);
    }
    ws.send(Buffer.concat([clientHeader, msg]));
  });

  // Pacote do navegador -> filtra pacote de controle "port" e encaminha payload ao xashds
  ws.on("message", (data) => {
    if (closed) return;
    const buf = Buffer.isBuffer(data) ? data : Buffer.from(data);
    if (buf.length === 0) return;

    // 1. Pacote de controle do cliente web (\xff\xff\xff\xffport + 2 bytes): nao enviar ao xashds
    if (buf.length === 10 && buf.subarray(0, 8).equals(PORT_CMD)) {
      const virtualPort = buf.readUInt16BE(8);
      console.log(`Handshake do cliente web recebido (porta virtual :${virtualPort})`);
      return;
    }

    // 2. Pacote normal de jogo: [4 bytes IP][2 bytes Porta][payload UDP]
    if (buf.length <= 6) return;
    clientHeader = buf.subarray(0, 6);
    const payload = buf.subarray(6);

    if (rxCount < 3) {
      rxCount++;
      console.log(`RX navegador -> xashds (${payload.length} bytes, hex: ${payload.subarray(0, 8).toString("hex")})`);
    }
    udp.send(payload, XASH_PORT, XASH_HOST);
  });

  ws.on("close", cleanup);
  ws.on("error", cleanup);
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`escutando em :${PORT} -> encaminhando para ${XASH_HOST}:${XASH_PORT}`);
});
