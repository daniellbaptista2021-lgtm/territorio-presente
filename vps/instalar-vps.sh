#!/bin/bash
# Território Próprio — instalador para VPS (Ubuntu 22.04/24.04 ou Debian 12).
#
# Uso (no terminal da VPS, como root):
#   curl -fsSL https://raw.githubusercontent.com/daniellbaptista2021-lgtm/territorio-presente/main/vps/instalar-vps.sh | bash
#
# O que faz:
#   1. Cria o usuário `territorio` (o agente nunca roda como root)
#   2. Instala o OpenClaw 2026.9.9 + Node próprio (instalador oficial, rootless)
#   3. Transcrição de áudio local (faster-whisper)
#   4. HTTPS automático com Caddy em https://<ip-com-traços>.sslip.io
#      (ou no seu domínio: DOMINIO=agente.meusite.com.br antes do comando)
#   5. A configuração completa do Território (territorio-setup.mjs --vps)
#   6. Mostra o link do seu agente no final
#
# Rodar de novo é seguro: completa o que faltar e não apaga nada.
set -uo pipefail
TTY=/dev/tty; { : <"$TTY"; } 2>/dev/null || TTY=/dev/stdin

KIT_URL="${TERRITORIO_KIT_URL:-https://raw.githubusercontent.com/daniellbaptista2021-lgtm/territorio-presente/main/vps}"
VERSAO="${TERRITORIO_OPENCLAW_VERSAO:-2026.9.9}"
USUARIO=territorio
V=$'\e[1;31m'; B=$'\e[1m'; D=$'\e[2m'; Z=$'\e[0m'; OK=$'\e[1;32m'

titulo() {
  echo
  printf '%s' "$V"
  echo "  ─────────────────────────────────────────────────────────"
  echo "   TERRITÓRIO PRÓPRIO — $1"
  echo "  ─────────────────────────────────────────────────────────"
  printf '%s\n' "$Z"
}
passo() { printf '  %s→%s %s\n' "$D" "$Z" "$1"; }
falhar() { echo; printf '%s  Não deu certo.%s %s\n' "$V" "$Z" "$1"; echo "  Rode o mesmo comando de novo: ele continua de onde parou."; exit 1; }

titulo "instalador para VPS"
[ "$(id -u)" = "0" ] || falhar "Rode como root (no terminal da VPS, digite: sudo -i e depois o comando)."
command -v apt-get >/dev/null || falhar "Este instalador é para Ubuntu ou Debian."
ARQ="$(uname -m)"
case "$ARQ" in x86_64|aarch64) ;; *) falhar "Processador $ARQ não suportado (use uma VPS x86_64 ou ARM64)." ;; esac
MEM_MB="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
[ "$MEM_MB" -lt 1800 ] && passo "${B}Atenção:${Z} a VPS tem ${MEM_MB} MB de RAM. O recomendado é 2 GB ou mais (4 GB para áudio)."

# --------------------------------------------------------- 1. Pacotes base
passo "Atualizando o sistema e instalando o básico (1 a 3 minutos)..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1
apt-get install -y -qq curl ca-certificates git tar gzip python3 python3-venv python3-pip \
  ffmpeg poppler-utils librsvg2-bin fontconfig fonts-dejavu-core fonts-liberation2 python3-pil sudo \
  >/dev/null 2>&1 || falhar "Não consegui instalar os pacotes básicos (apt)."

# Sem swap, VPS pequena mata o processo na hora de baixar o modelo de áudio.
if [ "$(swapon --show | wc -l)" = "0" ] && [ "$MEM_MB" -lt 6000 ]; then
  passo "Criando 2 GB de memória extra (swap)..."
  fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
  if chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile; then
    grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
fi

# ------------------------------------------------------------ 2. Usuário
if ! id "$USUARIO" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$USUARIO" || falhar "Não consegui criar o usuário $USUARIO."
fi
# O agente pode instalar programas que você pedir (como no Território).
echo "$USUARIO ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-territorio && chmod 440 /etc/sudoers.d/90-territorio
loginctl enable-linger "$USUARIO" >/dev/null 2>&1 || true
UID_T="$(id -u "$USUARIO")"
HOME_T="$(getent passwd "$USUARIO" | cut -d: -f6)"
for _ in $(seq 1 10); do [ -S "/run/user/$UID_T/bus" ] && break; systemctl start "user@$UID_T.service" >/dev/null 2>&1; sleep 1; done
como() {
  sudo -u "$USUARIO" -H env XDG_RUNTIME_DIR="/run/user/$UID_T" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_T/bus" \
    PATH="$HOME_T/.openclaw/bin:$HOME_T/.openclaw/tools/node/bin:/usr/local/bin:/usr/bin:/bin" "$@"
}

# ------------------------------------------------------- 3. Arquivos do kit
KIT="$HOME_T/territorio-kit"
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || echo /nao-existe)"
if [ -d "$AQUI/../arquivos/setup" ]; then
  passo "Usando os arquivos do pacote ao lado deste instalador."
  rm -rf "$KIT"; mkdir -p "$KIT"; cp -R "$AQUI/../arquivos" "$KIT/"
else
  passo "Baixando os arquivos do Território..."
  rm -rf "$KIT.tmp"; mkdir -p "$KIT.tmp"
  curl -fsSL "$KIT_URL/territorio-vps.tar.gz" | tar -xz -C "$KIT.tmp" || falhar "Não consegui baixar os arquivos do Território."
  rm -rf "$KIT"; mv "$KIT.tmp" "$KIT"
fi
chown -R "$USUARIO:$USUARIO" "$KIT"

# ---------------------------------------------------------- 4. OpenClaw
if como "$HOME_T/.openclaw/bin/openclaw" --version 2>/dev/null | grep -q "$VERSAO"; then
  passo "OpenClaw $VERSAO já instalado."
else
  passo "Instalando o OpenClaw $VERSAO (motor dos agentes)..."
  OFICIAL="$HOME_T/install-cli.sh"
  curl -fsSL --proto '=https' --tlsv1.2 https://openclaw.ai/install-cli.sh -o "$OFICIAL" 2>/dev/null \
    || cp "$KIT/arquivos/setup/oficiais/install-cli.sh" "$OFICIAL"
  chown "$USUARIO:$USUARIO" "$OFICIAL"
  como bash "$OFICIAL" --prefix "$HOME_T/.openclaw" --version "$VERSAO" --no-onboard >/dev/null 2>&1 \
    || como bash "$OFICIAL" --prefix "$HOME_T/.openclaw" --version "$VERSAO" --no-onboard \
    || falhar "A instalação do OpenClaw falhou."
  rm -f "$OFICIAL"
fi

# ------------------------------------------------- 5. Áudio do WhatsApp
passo "Preparando a transcrição de áudio (pode levar alguns minutos)..."
R="$(como bash "$KIT/arquivos/voz/preparar-voz.sh" 2>/dev/null | tail -1)"
[ "$R" = "pronto" ] && passo "Transcrição de áudio: ${B}pronta${Z}" || passo "Transcrição de áudio: ${B}pulada${Z} ${D}($R)${Z}"

# ---------------------------------------------------- 6. HTTPS (Caddy)
IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null || curl -4 -fsS --max-time 10 https://ifconfig.me 2>/dev/null || hostname -I | awk '{print $1}')"
DOMINIO="${DOMINIO:-${IP//./-}.sslip.io}"
ORIGEM="https://$DOMINIO"
if ! command -v caddy >/dev/null; then
  passo "Instalando o Caddy (cadeado HTTPS automático)..."
  apt-get install -y -qq caddy >/dev/null 2>&1 || {
    apt-get install -y -qq debian-keyring debian-archive-keyring apt-transport-https gnupg >/dev/null 2>&1
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' > /etc/apt/sources.list.d/caddy-stable.list
    apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq caddy >/dev/null 2>&1
  } || falhar "Não consegui instalar o Caddy."
fi
cat > /etc/caddy/Caddyfile <<EOF
# Território Próprio — o painel do agente com HTTPS automático.
$DOMINIO {
	reverse_proxy 127.0.0.1:18789
}
EOF
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow 80/tcp >/dev/null; ufw allow 443/tcp >/dev/null
fi
systemctl enable caddy >/dev/null 2>&1
systemctl restart caddy || falhar "O Caddy não subiu (as portas 80/443 estão livres?)."
passo "Endereço do seu agente: ${B}$ORIGEM${Z}"

# --------------------------------------------- 7. Configuração completa
SAIDA="$HOME_T/.territorio-saida.json"
rm -f "$SAIDA"
NODE="$HOME_T/.openclaw/tools/node/bin/node"
[ -x "$NODE" ] || NODE="$(command -v node)"
como env OPENCLAW_BIN="$HOME_T/.openclaw/bin/openclaw" TERRITORIO_SAIDA="$SAIDA" \
  "$NODE" "$KIT/arquivos/setup/territorio-setup.mjs" --vps --origem "$ORIGEM" "$@" <"$TTY" \
  || falhar "A configuração parou no meio."

URL="$(como "$NODE" -e 'try{const j=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));if(j.url)console.log(j.url)}catch{}' "$SAIDA" 2>/dev/null)"
rm -f "$SAIDA"
if [ -n "$URL" ]; then
  echo "$URL" > /root/link-do-meu-agente.txt; chmod 600 /root/link-do-meu-agente.txt
fi

titulo "pronto"
printf '%s  ✅  Seu Território está no ar nesta VPS, 24 horas por dia.%s\n' "$OK" "$Z"
echo
if [ -n "$URL" ]; then
  echo "  ${B}Abra no navegador (computador ou celular):${Z}"
  echo "  $URL"
  echo
  echo "  ${D}Guarde este link: ele é a chave do seu agente. Ficou salvo em /root/link-do-meu-agente.txt${Z}"
fi
echo "  ${D}Se o navegador disser que o site não é seguro, espere 1 minuto (o cadeado HTTPS está sendo emitido).${Z}"
echo
echo "  Comandos úteis (como root):"
echo "    Ver o link de novo:   cat /root/link-do-meu-agente.txt"
echo "    Conectar WhatsApp:    sudo -u $USUARIO -H $HOME_T/.openclaw/bin/openclaw channels login --channel whatsapp"
echo "    (ou pelo painel do agente: Canais → WhatsApp → Conectar)"
echo "    Reinstalar/ajustar:   rode o mesmo comando de instalação de novo"
echo
