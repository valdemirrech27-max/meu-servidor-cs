#!/usr/bin/env python3
"""Converte nomes de pastas/arquivos para minusculo (Linux diferencia
maiusculas; sem isso aparece 'map de_dust2 doesn't exist') e cria os
arquivos minimos que o Xash3D exige."""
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


# gfx.wad minimo (o servidor dedicado nao desenha nada, mas o engine procura o arquivo)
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

ensure("/server/cstrike/server.cfg", 'hostname "CS 1.6 Web Server"\n')

# Garante que o engine saiba qual .so carregar no Linux, mesmo que o
# liblist.gam/gameinfo.txt vindo do zip de Windows so cite o mp.dll.
for cfg in ("/server/cstrike/liblist.gam", "/server/cstrike/gameinfo.txt"):
    if not os.path.exists(cfg):
        continue
    with open(cfg, "r", errors="ignore") as f:
        txt = f.read()
    if "gamedll_linux" not in txt:
        with open(cfg, "a") as f:
            f.write('\ngamedll_linux "dlls/cs.so"\n')
        print("adicionado gamedll_linux em", cfg)

# Checagem de arquivos que o servidor dedicado exige de verdade.
# (Testado: sem valve/delta.lst o xashds encerra com "caught an error".)
faltando = [p for p in ("/server/valve/delta.lst",) if not os.path.exists(p)]
if faltando:
    print("ERRO CRITICO: arquivos obrigatorios ausentes nos parte*.zip:")
    for p in faltando:
        print("   -", p)
    print("Inclua a pasta valve/ completa da instalacao do CS 1.6 (delta.lst, etc).")
    raise SystemExit(1)

mapas = [m for m in os.listdir("/server/cstrike/maps") if m.endswith(".bsp")] \
    if os.path.isdir("/server/cstrike/maps") else []
print("Mapas (.bsp) encontrados:", len(mapas))
if not os.path.exists("/server/cstrike/maps/de_dust2.bsp"):
    print("AVISO: cstrike/maps/de_dust2.bsp nao encontrado; ajuste a variavel MAP no Render.")

print("lowercase.py: ok")
