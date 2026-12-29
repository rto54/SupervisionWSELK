#!/bin/bash
# uninstall-sonde.sh : retire la sonde Suricata.
# L'agent Wazuh est conservé, sauf avec --avec-agent.

set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID -eq 0 ]] || { echo "À lancer en root." >&2; exit 1; }
AGENT=no
case "${1:-}" in
    "") ;;
    --avec-agent) AGENT=yes ;;
    *) echo "Usage : $0 [--avec-agent]" >&2; exit 1 ;;
esac

echo "Suppression de Suricata, de ses règles et de ses journaux."
[[ $AGENT == no ]] || echo "L'agent Wazuh sera supprimé aussi."
read -r -p "Continuer ? (oui/non) : " rep
[[ $rep == oui ]] || { echo "Annulé."; exit 1; }

systemctl disable --now sonde-regles.timer suricata.service sonde-capture.service
rm -f /etc/systemd/system/sonde-{capture.service,regles.service,regles.timer}
rm -rf /etc/systemd/system/suricata.service.d
apt-get purge -y suricata suricata-update
rm -rf /etc/suricata /var/lib/suricata /var/log/suricata

if [[ $AGENT == yes ]]; then
    apt-mark unhold wazuh-agent
    apt-get purge -y wazuh-agent
    rm -rf /var/ossec /etc/apt/sources.list.d/wazuh.list /usr/share/keyrings/wazuh.gpg
elif [[ -f /var/ossec/etc/ossec.conf ]]; then
    sed -i '/<!-- sonde-suricata : début -->/,/<!-- sonde-suricata : fin -->/d' /var/ossec/etc/ossec.conf
    systemctl restart wazuh-agent
fi
systemctl daemon-reload
echo "Terminé. /etc/sonde-suricata.conf est conservé."
[[ $AGENT == no ]] || echo "Penser à supprimer l'agent côté serveur Wazuh."
