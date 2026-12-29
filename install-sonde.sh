#!/bin/bash
#
# install-sonde.sh : installe une sonde réseau Suricata (IDS passif) et l'agent
#                    Wazuh qui transmet ses alertes au serveur Wazuh.
# Systèmes : Debian 12/13, Ubuntu 22.04/24.04
# Config   : /etc/sonde-suricata.conf (root, chmod 600)
# Relançable : une nouvelle exécution applique la configuration modifiée.

set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive

CONFIG="${SONDE_CONF:-/etc/sonde-suricata.conf}"
SURICATA_YAML=/etc/suricata/suricata.yaml
SONDE_YAML=/etc/suricata/sonde.yaml
OSSEC_CONF=/var/ossec/etc/ossec.conf
EVE=/var/log/suricata/eve.json

info() { echo "[+] $*"; }
die()  { echo "ERREUR : $*" >&2; exit 1; }
trap 'echo "ERREUR : arrêt à la ligne $LINENO, installation incomplète." >&2' ERR

# === VÉRIFICATIONS (rien n'est modifié avant la fin de ce bloc) ===
[[ $EUID -eq 0 ]] || die "à lancer en root."
command -v apt-get >/dev/null || die "Debian ou Ubuntu requis."
[[ -f $CONFIG ]] || die "$CONFIG absent : partir de sonde-suricata.conf.example."
[[ $(stat -c %u "$CONFIG") == 0 && $(stat -c %a "$CONFIG") =~ 00$ ]] ||
    die "$CONFIG doit appartenir à root, en chmod 600."
CAPTURE_IF=""; HOME_NET="[192.168.0.0/16,10.0.0.0/8,172.16.0.0/12]"
WAZUH_MANAGER=""; WAZUH_AGENT_VERSION=""; WAZUH_AGENT_NAME=""; WAZUH_AGENT_GROUP=""
WAZUH_REGISTRATION_PASSWORD=""
# shellcheck source=/dev/null
source "$CONFIG"

[[ -n $CAPTURE_IF ]] || die "CAPTURE_IF n'est pas renseigné."
[[ $CAPTURE_IF =~ ^[A-Za-z0-9_.-]+$ && -e /sys/class/net/$CAPTURE_IF ]] ||
    die "interface introuvable : $CAPTURE_IF (voir : ip -br link)"
[[ -z $(ip -4 -o addr show dev "$CAPTURE_IF") ]] ||
    die "$CAPTURE_IF a une adresse IP : utiliser une interface dédiée à la capture."
[[ $HOME_NET =~ ^[][0-9a-fA-F:./,!\ ]+$ ]] || die "HOME_NET invalide : $HOME_NET"
[[ $WAZUH_MANAGER =~ ^[A-Za-z0-9.:-]+$ ]] || die "WAZUH_MANAGER absent ou invalide."

AGENT_PRESENT=no
if dpkg-query -W -f='${db:Status-Status}' wazuh-agent 2>/dev/null | grep -x installed >/dev/null; then
    AGENT_PRESENT=yes
else
    [[ $WAZUH_AGENT_VERSION =~ ^4\.[0-9]+\.[0-9]+$ ]] ||
        die "WAZUH_AGENT_VERSION doit être de la forme 4.x.y (version du serveur ou inférieure)."
    for port in 1514 1515; do
        timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$WAZUH_MANAGER" "$port" 2>/dev/null ||
            die "$WAZUH_MANAGER ne répond pas sur le port $port/tcp (pare-feu ?)."
    done
fi

# === PAQUETS ===
info "Installation de Suricata..."
apt-get update
apt-get install -y suricata suricata-update jq ethtool tcpdump curl gnupg

# === INTERFACE DE CAPTURE ===
info "Interface de capture : $CAPTURE_IF"
cat > /etc/systemd/system/sonde-capture.service <<UNIT
[Unit]
Description=Interface de capture de la sonde Suricata
After=network.target
Before=suricata.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/ip link set dev $CAPTURE_IF up promisc on
# Les paquets regroupés par la carte faussent l'analyse
ExecStart=-/sbin/ethtool -K $CAPTURE_IF gro off lro off
# L'interface écoute sans jamais prendre d'adresse
ExecStart=-/sbin/sysctl -q -w net.ipv6.conf.$CAPTURE_IF.disable_ipv6=1

[Install]
WantedBy=multi-user.target
UNIT
mkdir -p /etc/systemd/system/suricata.service.d
cat > /etc/systemd/system/suricata.service.d/sonde.conf <<'UNIT'
[Unit]
Requires=sonde-capture.service
After=sonde-capture.service
UNIT

# === CONFIGURATION SURICATA ===
# Le fichier du paquet reste intact, sauf une ligne include à la fin :
# les sections de sonde.yaml remplacent alors les siennes.
info "Configuration de Suricata..."
cat > "$SONDE_YAML" <<YAML
%YAML 1.1
---
# Généré par install-sonde.sh : modifier $CONFIG puis relancer le script.
# vars remplace toute la section d'origine : garder ici toutes les variables,
# sinon les règles qui les utilisent sont refusées.
vars:
  address-groups:
    HOME_NET: "$HOME_NET"
    EXTERNAL_NET: "!\$HOME_NET"
    HTTP_SERVERS: "\$HOME_NET"
    SMTP_SERVERS: "\$HOME_NET"
    SQL_SERVERS: "\$HOME_NET"
    DNS_SERVERS: "\$HOME_NET"
    TELNET_SERVERS: "\$HOME_NET"
    AIM_SERVERS: "\$EXTERNAL_NET"
    DC_SERVERS: "\$HOME_NET"
    DNP3_SERVER: "\$HOME_NET"
    DNP3_CLIENT: "\$HOME_NET"
    MODBUS_CLIENT: "\$HOME_NET"
    MODBUS_SERVER: "\$HOME_NET"
    ENIP_CLIENT: "\$HOME_NET"
    ENIP_SERVER: "\$HOME_NET"
  port-groups:
    HTTP_PORTS: "80"
    SHELLCODE_PORTS: "!80"
    ORACLE_PORTS: 1521
    SSH_PORTS: 22
    DNP3_PORTS: 20000
    MODBUS_PORTS: 502
    FILE_DATA_PORTS: "[\$HTTP_PORTS,110,143]"
    FTP_PORTS: 21
    GENEVE_PORTS: 6081
    VXLAN_PORTS: 4789
    TEREDO_PORTS: 3544

af-packet:
  - interface: $CAPTURE_IF
    cluster-id: 99
    cluster-type: cluster_flow
    defrag: yes
    checksum-checks: no

default-rule-path: /var/lib/suricata/rules
rule-files:
  - suricata.rules

# Seules les alertes partent vers Wazuh : tout journaliser (flux, DNS, TLS)
# remplirait vite son index.
outputs:
  - eve-log:
      enabled: yes
      filetype: regular
      filename: eve.json
      community-id: true
      types:
        - alert:
            tagged-packets: no
YAML
[[ -f $SURICATA_YAML.orig ]] || cp -p "$SURICATA_YAML" "$SURICATA_YAML.orig"
grep -q '^include: sonde.yaml$' "$SURICATA_YAML" || printf '\ninclude: sonde.yaml\n' >> "$SURICATA_YAML"

# Une copie de trafic est rarement parfaite : ces règles sur l'état des paquets
# produiraient surtout du bruit.
[[ -f /etc/suricata/disable.conf ]] || cat > /etc/suricata/disable.conf <<'RULES'
group:stream-events.rules
group:decoder-events.rules
RULES

info "Téléchargement des règles Emerging Threats Open..."
suricata-update
[[ -s /var/lib/suricata/rules/suricata.rules ]] || die "aucune règle téléchargée."
suricata -T -c "$SURICATA_YAML" || die "configuration Suricata refusée (voir ci-dessus)."

cat > /etc/systemd/system/sonde-regles.service <<'UNIT'
[Unit]
Description=Mise à jour des règles Suricata
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/bin/suricata-update
ExecStart=/usr/bin/suricatasc -c ruleset-reload-nonblocking
UNIT
cat > /etc/systemd/system/sonde-regles.timer <<'UNIT'
[Unit]
Description=Mise à jour quotidienne des règles Suricata

[Timer]
OnCalendar=*-*-* 03:30:00
RandomizedDelaySec=30min
Persistent=true

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable sonde-capture.service suricata.service sonde-regles.timer
systemctl restart sonde-capture.service
systemctl restart suricata.service
systemctl start sonde-regles.timer

# === AGENT WAZUH ===
if [[ $AGENT_PRESENT == yes ]]; then
    info "Agent Wazuh déjà installé : version et serveur inchangés."
else
    info "Installation de l'agent Wazuh $WAZUH_AGENT_VERSION..."
    curl -fsSL https://packages.wazuh.com/key/GPG-KEY-WAZUH | gpg --dearmor --yes -o /usr/share/keyrings/wazuh.gpg
    chmod 644 /usr/share/keyrings/wazuh.gpg
    echo "deb [signed-by=/usr/share/keyrings/wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" \
        > /etc/apt/sources.list.d/wazuh.list
    apt-get update
    export WAZUH_MANAGER WAZUH_AGENT_NAME="${WAZUH_AGENT_NAME:-$(hostname -s)}"
    [[ -z $WAZUH_AGENT_GROUP ]] || export WAZUH_AGENT_GROUP
    [[ -z $WAZUH_REGISTRATION_PASSWORD ]] || export WAZUH_REGISTRATION_PASSWORD
    apt-get install -y "wazuh-agent=$WAZUH_AGENT_VERSION-*"
    # L'agent ne doit jamais être plus récent que le serveur
    apt-mark hold wazuh-agent
fi

[[ -f $OSSEC_CONF ]] || die "$OSSEC_CONF introuvable."
if ! grep -qF "<location>$EVE</location>" "$OSSEC_CONF"; then
    # Un bloc <ossec_config> à part : un <localfile> hors bloc empêche l'agent de démarrer
    cat >> "$OSSEC_CONF" <<XML

<!-- sonde-suricata : début -->
<ossec_config>
  <localfile>
    <log_format>json</log_format>
    <location>$EVE</location>
  </localfile>
</ossec_config>
<!-- sonde-suricata : fin -->
XML
fi
systemctl daemon-reload
systemctl enable wazuh-agent
systemctl restart wazuh-agent

info "Installation terminée. Vérifier avec : ./verifier-sonde.sh"
