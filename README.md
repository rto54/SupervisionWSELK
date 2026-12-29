# Sonde Suricata + agent Wazuh

Installe une sonde réseau passive (IDS) dans une petite VM Proxmox. Suricata analyse une copie du trafic, et l'agent Wazuh transmet ses alertes à un serveur Wazuh **déjà en place**.

```text
switch (port mirroring) -> carte réseau dédiée -> vmbr9 -> VM : Suricata -> eve.json -> agent Wazuh -> serveur Wazuh
```

Ce dépôt n'installe ni le serveur Wazuh, ni Elasticsearch, ni Kibana : le tableau de bord de Wazuh suffit.

## Est-ce utile chez vous ?

- **Oui**, pour voir le trafic entre machines d'un même VLAN, que la passerelle ne voit pas.
- **Non**, si l'IDS de la passerelle couvre déjà ce qui vous intéresse (Internet et inter-VLAN).

La sonde ne voit que ce que le switch lui copie. Le trafic entre deux VMs d'un même nœud et d'un même bridge ne passe pas par le switch : il lui échappe. Elle détecte, elle ne bloque rien.

## Prérequis

- Un switch qui gère le port mirroring.
- Sur le nœud Proxmox, **un port réseau physique libre**, réservé à la capture.
- Un serveur Wazuh 4.x joignable depuis la VM sur les ports 1514/tcp et 1515/tcp.
- Une VM Debian 12/13 ou Ubuntu 22.04/24.04 : 2 vCPU, 4 Go de RAM, 32 Go de disque pour commencer.

## 1. Switch

Activer le port mirroring : en source, le port à surveiller ; en destination, celui relié à la carte dédiée du nœud. Le port de destination ne sert plus à rien d'autre.

## 2. Nœud Proxmox

Dans `/etc/network/interfaces`, en remplaçant `enp2s0` par la carte dédiée. **Ne pas utiliser celle de `vmbr0`**, sous peine de perdre l'accès au nœud.

```text
auto enp2s0
iface enp2s0 inet manual

auto vmbr9
iface vmbr9 inet manual
    bridge-ports enp2s0
    bridge-stp off
    bridge-fd 0
    bridge-ageing 0
```

`bridge-ageing 0` est indispensable : sans lui, le bridge apprend les adresses et ne transmet presque rien à la VM.

```bash
ifreload -a
qm set <VMID> --net1 virtio,bridge=vmbr9,firewall=0
```

`net0` reste l'interface d'administration, sur `vmbr0`.

Si la VM ne voit toujours rien, vérifier que le trafic arrive sur le nœud (`tcpdump -ni enp2s0`). Si oui, une alternative est de passer la carte directement à la VM (PCI passthrough).

## 3. Installation dans la VM

En root :

```bash
apt install git
git clone https://github.com/rto54/SupervisionWSELK /root/sonde-suricata
cd /root/sonde-suricata
ip -br link                                   # repérer l'interface de capture
install -m 600 sonde-suricata.conf.example /etc/sonde-suricata.conf
nano /etc/sonde-suricata.conf
./install-sonde.sh
./verifier-sonde.sh
```

L'agent ne doit pas être plus récent que le serveur. Pour connaître la version du serveur, y lancer `/var/ossec/bin/wazuh-control info`.

Pour modifier la configuration, éditer `/etc/sonde-suricata.conf` puis relancer `./install-sonde.sh`. Le serveur et la version d'un agent déjà installé ne sont pas modifiés.

## 4. Voir les alertes

Dans le tableau de bord Wazuh, filtrer sur `rule.groups: suricata`. Aucune configuration n'est nécessaire côté serveur.

Wazuh classe ces alertes à un niveau bas par défaut. Pour être prévenu des plus graves, ajouter une règle locale sur `alert.severity`.

## Ce que fait l'installation

- Suricata en écoute seule, avec les règles Emerging Threats Open, mises à jour chaque nuit.
- Seules les alertes sont écrites dans `eve.json`, pour ne pas saturer l'index de Wazuh.
- Les réglages sont dans `/etc/suricata/sonde.yaml`. L'original est gardé dans `suricata.yaml.orig`.
- Les règles trop bruyantes sur une copie de trafic sont désactivées dans `/etc/suricata/disable.conf`. Y ajouter le `sid` d'un faux positif, puis lancer `systemctl start sonde-regles`.
- La version de l'agent Wazuh est figée (`apt-mark hold`).

## Dépannage

| Symptôme | Piste |
|---|---|
| `aucun paquet unicast` | Port mirroring du switch, `bridge-ageing 0`, `net1` sur le bon bridge |
| `ne répond pas sur le port 1514` ou `1515` | Pare-feu entre la VM et le serveur Wazuh |
| `agent non connecté` | `tail /var/ossec/logs/ossec.log` ; agent plus récent que le serveur, ou mot de passe d'enrôlement |
| Aucune alerte | Normal sur un réseau calme. Vérifier que le nombre de règles actives n'est pas nul |

## Désinstallation

```bash
./uninstall-sonde.sh                # garde l'agent Wazuh
./uninstall-sonde.sh --avec-agent   # supprime aussi l'agent
```

## État des tests

Testé avec Suricata 7.0.3 sur Ubuntu 24.04 : configuration, capture sur une interface dédiée, trafic avec VLAN, détection, rechargement des règles. **Pas encore testé :** l'enrôlement réel de l'agent Wazuh, le téléchargement des règles et un vrai port mirroring.
