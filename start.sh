#!/bin/sh
# Inicia o servidor dedicado Xash3D (CS 1.6) e o proxy WebSocket->UDP.
# A porta UDP do servidor é FIXA (27015). Não há detecção de porta:
# a detecção com "ss -uln" pegava as portas efêmeras do proxy Node
# e por isso "mudava a cada vez".

set -u
cd /server

XASH_PORT="${XASH_PORT:-27015}"
MAP="${MAP:-de_dust2}"
MAXPLAYERS="${MAXPLAYERS:-12}"
export XASH_PORT

echo "== Iniciando xashds (UDP 127.0.0.1:$XASH_PORT, mapa $MAP, $MAXPLAYERS slots) =="
# (sem stdbuf: o xashds é 32-bit e o libstdbuf do sistema é 64-bit; o engine
#  já escreve no stdout sem buffer, então os logs aparecem em tempo real)
./xashds -dedicated -game cstrike \
    -ip 127.0.0.1 -port "$XASH_PORT" \
    +exec xashweb.cfg +maxplayers "$MAXPLAYERS" +map "$MAP" \
    2>&1 | sed -u 's/^/[xash] /' &
XASH_PID=$!

echo "== Iniciando proxy WS->UDP (HTTP :${PORT:-8080}) =="
node /server/proxy/index.js 2>&1 | sed -u 's/^/[proxy] /' &
PROXY_PID=$!

# Se qualquer um dos dois morrer, derruba o container (o Render reinicia).
while kill -0 "$XASH_PID" 2>/dev/null && kill -0 "$PROXY_PID" 2>/dev/null; do
    sleep 5
done
echo "== Um dos processos terminou; encerrando =="
kill "$XASH_PID" "$PROXY_PID" 2>/dev/null
exit 1
