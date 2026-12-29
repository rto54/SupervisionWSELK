#!/bin/bash
# verifier-sonde.sh : contrôle la chaîne miroir -> Suricata -> agent Wazuh.
# Ne modifie rien. Code retour : 0 = tout est bon, 1 = au moins un problème.

set -uo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID -eq 0 ]] || { echo "À lancer en root." >&2; exit 1; }
CAPTURE_IF=""
# shellcheck source=/dev/null
source "${SONDE_CONF:-/etc/sonde-suricata.conf}" || exit 1
EVE=/var/log/suricata/eve.json
RC=0
ok() { echo "OK      $*"; }
ko() { echo "ÉCHEC   $*"; RC=1; }

for unit in sonde-capture suricata wazuh-agent sonde-regles.timer; do
    if systemctl is-active --quiet "$unit"; then ok "service $unit"; else ko "service $unit arrêté (journalctl -u $unit)"; fi
done

# Du trafic unicast entre d'autres machines prouve que le miroir fonctionne :
# sans lui, on ne voit passer que de la diffusion.
echo "        capture de 10 secondes sur $CAPTURE_IF..."
n=$(timeout 10 tcpdump -i "$CAPTURE_IF" -nn -l -c 200 'not ether multicast' 2>/dev/null | grep -c ' > ')
if [[ $n -gt 0 ]]; then ok "miroir : $n paquets unicast vus"; else ko "miroir : aucun paquet unicast (port mirroring, bridge)"; fi

n=$(grep -c '^alert' /var/lib/suricata/rules/suricata.rules 2>/dev/null)
if [[ ${n:-0} -gt 0 ]]; then ok "$n règles actives"; else ko "aucune règle active (suricata-update)"; fi

if [[ -f $EVE ]]; then
    n=$(jq -R 'fromjson? | select(.event_type == "alert") | 1' "$EVE" 2>/dev/null | wc -l)
    ok "$n alertes dans $EVE"
else
    ko "$EVE absent"
fi

if grep -q "^status='connected'" /var/ossec/var/run/wazuh-agentd.state 2>/dev/null
then ok "agent connecté au serveur Wazuh"
else ko "agent non connecté (tail /var/ossec/logs/ossec.log)"
fi
exit $RC
