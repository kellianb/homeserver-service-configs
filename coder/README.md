# Coder

Remote development workspaces at <https://code.kellian.cloud>. Coder itself runs in `pve01-docker`. The workspaces are containers on a separate Docker daemon in the LXC `pve01-workspaces`, so Coder needs no access to the Docker socket next to the other services. Each workspace mounts one project folder (`/projects/<project>`).

| LXC | IP | Runs |
|---|---|---|
| `pve01-docker` (102) | 192.168.178.204 | Coder, Traefik, authentik, PostgreSQL |
| `pve01-workspaces` (103) | 192.168.178.205 | Workspaces, `/projects` |

- Coder controls the workspace daemon over TCP 2376 with client certificates (mTLS).
- Workspaces connect to Coder over HTTPS, directly to Traefik on the LAN.
- Browser, Zed and Rider all connect through Coder. Workspaces need no published ports or DNS entries.

Files:

- `compose.yml`: the Coder server
- `template/main.tf`: the workspace template
- `create-docker-certs.sh`: creates the mTLS certificates
- `../authentik/blueprints/coder-oidc.yaml`: login, limited to the group `homeserver-admin-apps`
- `../postgresql/init/03-provision-coder.sh`: database and role

To use another IP for `pve01-workspaces`, change `DOCKER_HOST` in `compose.yml` and the commands below.

## Setup

### 1. Create the workspace LXC

Run on the Proxmox host. Adjust the ID, IP, template, sizes and `PROJECTS`, the folder on the Proxmox host that holds the code.

```bash
PROJECTS=/path/on/pve01/projects

# uid 1000 in an unprivileged LXC is uid 101000 on the Proxmox host
install -d -o 101000 -g 101000 -m 0755 "$PROJECTS"

pct create 103 "local:vztmpl/<debian template>.tar.zst" \
  --hostname pve01-workspaces --unprivileged 1 --features nesting=1,keyctl=1 \
  --cores 4 --memory 12288 --rootfs local-lvm:64 --onboot 1 \
  --net0 name=eth0,bridge=vmbr0,firewall=1,ip=192.168.178.205/24,gw=192.168.178.1 \
  --nameserver 192.168.178.1 \
  --mp0 "$PROJECTS",mp=/projects
pct start 103

pct exec 103 -- bash -c 'apt-get update && apt-get install -y curl && curl -fsSL https://get.docker.com | sh'
```

`/projects` is only needed in this LXC. Existing projects must be owned by uid 1000 as seen from inside it. Proxmox does not include bind mounts in LXC backups, so back up `PROJECTS` separately.

### 2. Set up mTLS

In `pve01-docker` as root, from the root of this repo:

```bash
coder/create-docker-certs.sh 192.168.178.205 /root/coder-certs
```

On the Proxmox host, copy the server files over and make Docker use them:

```bash
pct exec 103 -- mkdir -p -m 0700 /etc/docker/tls
for f in ca cert key; do
  pct pull 102 /root/coder-certs/server/$f.pem /root/$f.pem
  pct push 103 /root/$f.pem /etc/docker/tls/$f.pem --perms 0600
  rm /root/$f.pem
done

cat > /root/mtls.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/dockerd -H fd:// -H tcp://0.0.0.0:2376 --containerd=/run/containerd/containerd.sock --tlsverify --tlscacert=/etc/docker/tls/ca.pem --tlscert=/etc/docker/tls/cert.pem --tlskey=/etc/docker/tls/key.pem
EOF
pct exec 103 -- mkdir -p /etc/systemd/system/docker.service.d
pct push 103 /root/mtls.conf /etc/systemd/system/docker.service.d/mtls.conf
rm /root/mtls.conf
pct exec 103 -- bash -c 'systemctl daemon-reload && systemctl restart docker'
```

**Never expose the Docker port without `--tlsverify`.** Whoever can use it is root in this LXC.

### 3. Firewall

`pve01-docker` (102): add this rule **above** the rule that drops traffic to `+local_nets`, otherwise Coder can not reach the workspace daemon:

| Type | Action | Protocol | Destination | D.Port |
|---|---|---|---|---|
| out | ACCEPT | tcp | 192.168.178.205 | 2376 |

`pve01-workspaces` (103): create `/etc/pve/firewall/103.fw` on the Proxmox host:

```ini
[OPTIONS]
enable: 1
policy_in: DROP
policy_out: ACCEPT

[RULES]
IN ACCEPT -source 192.168.178.204 -p tcp -dport 2376 # Coder
OUT ACCEPT -dest 192.168.178.204 -p tcp -dport 443 # Traefik
OUT ACCEPT -dest 192.168.178.1 -p udp -dport 53 # DNS
OUT ACCEPT -dest 192.168.178.1 -p tcp -dport 53 # DNS
OUT DROP -dest 192.168.0.0/16,10.0.0.0/8,172.16.0.0/12 # Rest of the LAN
OUT DROP -dest 2000::/3,fc00::/7,fe80::/10 # No IPv6, LAN devices also have public IPv6 addresses
```

SSH to this LXC is blocked, use `pct enter 103` on the Proxmox host for a shell.

Then check the connection from `pve01-docker`:

```bash
DOCKER_CERT_PATH=/root/coder-certs/client docker --tlsverify -H tcp://192.168.178.205:2376 version
```

### 4. Create folders and secrets

In `pve01-docker` as root:

```bash
install -d -o 1016 -g 3500 -m 0750 /containers/volumes/coder

cd /containers/secrets
mkdir -p coder
chown --reference=postgresql coder
chmod --reference=postgresql coder

for f in ca cert key; do
  cp /root/coder-certs/client/$f.pem coder/docker_$f.pem
done
printf coder > postgresql/coder_user
for f in postgresql/coder_password authentik/coder_client_id authentik/coder_client_secret; do
  openssl rand -hex 32 | tr -d '\n' > $f
done
for f in postgresql/coder_* authentik/coder_* coder/*; do
  chown --reference=postgresql/authentik_password $f
  chmod --reference=postgresql/authentik_password $f
done

rm -r /root/coder-certs
```

### 5. Start the services

In `pve01-docker`, from the root of this repo. Postgres and authentik restart briefly.

```bash
docker compose -f postgresql/compose.yml up -d --wait

# Init scripts only run on an empty database, so run this one by hand
docker exec postgresql bash -c 'POSTGRES_USER=$(cat /run/secrets/PG_ADMIN_USER) POSTGRES_DB=postgres /docker-entrypoint-initdb.d/03-provision-coder.sh'

docker compose -f authentik/compose.yml up -d --wait
docker compose -f coder/compose.yml up -d
```

If Coder keeps restarting, check that the authentik blueprint "App - Coder (OIDC)" was applied. Coder needs the provider to exist when it starts.

### 6. Log in right away

Open <https://code.kellian.cloud/api/v2/users/oidc/callback> and log in with authentik.

**The first account becomes owner. Until it exists, anyone who can reach the site can claim it.**

### 7. Upload the template

Install the [Coder CLI](https://coder.com/docs/install) on your machine, then run from the root of this repo:

```bash
coder login https://code.kellian.cloud
coder templates push homeserver -d coder/template
```

Repeat the `push` after every change to the template.

## Usage

Create a workspace in the dashboard, or with the CLI:

```bash
coder create my-ws -t homeserver --parameter project=my-app
```

A missing project folder is created. If `project` is empty, the workspace name is used. Deleting a workspace deletes its home directory, but not the project folder.

### Zed

```bash
coder config-ssh # once
zed ssh://coder.my-ws/projects/my-app
```

### Rider

In JetBrains Toolbox, open **Manage Providers**, install **Coder** and sign in with `https://code.kellian.cloud`. Then pick the workspace and open `/projects/my-app`.

## Security

- Anyone who can edit templates, or who gets hold of Coder's client certificate, is effectively root in `pve01-workspaces` and can access all of `/projects`. They do not get access to `pve01-docker`.
- Both LXCs share the kernel of the Proxmox host. For untrusted users, use a VM instead of the LXC.
- The certificates are valid for 10 years. To renew or revoke them, repeat step 2, copy the client files again as in step 4 and restart Coder.
