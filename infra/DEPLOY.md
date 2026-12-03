# Deploying the API for $0: Oracle Always Free + Cloudflare

```
app ──https──▶ wellness-api.glitchfy.com ──▶ Cloudflare edge (TLS, DDoS, caching rules)
                                          │  Cloudflare Tunnel (outbound from the server;
                                          ▼  no ports open on the server)
                     Oracle Always Free VM (ARM, 4 CPU / 24 GB / up to 200 GB disk)
                     └─ docker compose: cloudflared → api → postgres (pgvector) + redis
                                        backup ──nightly pg_dump──▶ Cloudflare R2
```

| Piece | Cost |
|---|---|
| Oracle VM.Standard.A1.Flex, 4 OCPU / 24 GB, 150 GB boot volume | Always Free |
| Cloudflare DNS, proxy, Tunnel | Free plan |
| R2 backups (~0.5 GB per dump × 7 days) | Free tier is 10 GB |
| Domain | already have it |

The only paid thing anywhere is the domain. Oracle asks for a card at signup to
verify identity; Always Free resources are never charged.

Files involved: `docker-compose.yml` (base stack), `docker-compose.prod.yml`
(this deployment's overrides), `backup/` (nightly R2 dump), `sql/strip-dev-data.sql`,
`.env.example`, `../apps/api/Dockerfile`.

---

## 1. Cloudflare (dashboard, ~10 minutes)

### 1a. R2 bucket for backups
1. Sidebar **Storage & databases** → **R2** → *Create bucket* → `wellness-backups` (location: Automatic).
   Also create `wellness-media` now if you'll store media there.
2. **R2** → *Manage API tokens* → *Create API token* →
   permission **Object Read & Write**, scoped to `wellness-backups` (and `wellness-media`).
3. Save the **Access Key ID**, **Secret Access Key**, and your **Account ID**
   (shown on the R2 overview page). The secret is shown once.

### 1b. Tunnel
1. Sidebar **Zero Trust** (under *Protect & connect*) → *Networks* → *Tunnels* → *Create a tunnel* → **Cloudflared** →
   name it `wellness-api`. (Zero Trust's free plan may ask you to pick a team name
   and confirm the $0 plan the first time.)
2. On the install screen pick **Docker** and copy only the token: the long
   string after `--token`. That's `CLOUDFLARE_TUNNEL_TOKEN`. Don't run the command.
3. *Next* → **Public hostname**:
   - Subdomain `wellness-api`, domain `glitchfy.com`
   - Service type **HTTP**, URL **`api:3000`**

   Cloudflare creates the DNS record itself. `api:3000` is the compose service
   name; cloudflared runs in the same Docker network and resolves it.
   Keep the hostname one level deep (`wellness-api.glitchfy.com`, not
   `api.wellness.glitchfy.com`): the free Universal SSL certificate covers only
   `*.glitchfy.com`, so a deeper name fails TLS.

---

## 2. Oracle Cloud server (~20 minutes, plus capacity luck)

1. Sign up at cloud.oracle.com. **The home region is permanent** and Always Free
   ARM instances only run there. Busy regions (Ashburn, Frankfurt, London) often
   report *Out of capacity*; quieter ones are easier.
2. **Recommended:** *Billing* → upgrade to **Pay As You Go**. You still pay $0
   within Always Free limits, but Oracle stops reclaiming "idle" free VMs and
   ARM capacity is much easier to get. Add a $1 budget alert for peace of mind.
3. *Compute* → *Instances* → *Create instance*:
   - Image: **Canonical Ubuntu 24.04** (it picks the aarch64 build for ARM shapes)
   - Shape: **Ampere → VM.Standard.A1.Flex**, **4 OCPU, 24 GB** memory
   - Networking: defaults (new VCN, public subnet, public IPv4). The default
     security list allows only SSH (22). That's all you need: the Tunnel is outbound.
   - SSH keys: upload your `~/.ssh/id_ed25519.pub`
   - Boot volume: **150 GB** (the database is ~7.5 GB; leave room for growth and
     restore space. Always Free covers 200 GB total.)
   - If it fails with *Out of capacity*, retry later or try another availability domain.
4. SSH in and install Docker:
   ```bash
   ssh ubuntu@<public-ip>
   sudo apt-get update && sudo apt-get -y upgrade
   curl -fsSL https://get.docker.com | sudo sh
   sudo usermod -aG docker ubuntu && exit     # log back in so the group applies
   ```
5. Get the code and configure it:
   ```bash
   ssh ubuntu@<public-ip>
   git clone https://github.com/thuyiya/fitness_club.git wellness && cd wellness/infra
   cp .env.example .env && chmod 600 .env
   for k in POSTGRES_PASSWORD JWT_ACCESS_SECRET JWT_REFRESH_SECRET; do
     sed -i "s|^$k=.*|$k=$(openssl rand -hex 48)|" .env
   done
   nano .env    # fill CLOUDFLARE_TUNNEL_TOKEN and the R2_* values from step 1
   ```
   Keep a copy of `.env` somewhere safe, such as a password manager. Without
   `POSTGRES_PASSWORD` the backups are still readable, but every login token dies
   if the JWT secrets are lost.

All commands below run in `~/wellness/infra`. Save typing with:
```bash
alias dc='docker compose -f docker-compose.yml -f docker-compose.prod.yml'
```

---

## 3. Move the database (once)

The production database starts as a copy of your local one (the 1.9M USDA
foods, exercises and meals took hours to import and embed), with every dev
account stripped out.

**On your Mac:**
```bash
docker exec wellness-postgres-1 pg_dump -U wellness -d wellness -Fc -Z 6 > ~/wellness.dump   # ~500 MB, ~35 s
scp ~/wellness.dump ubuntu@<public-ip>:~/
```

**On the server:**
```bash
dc up -d postgres                                  # first start creates the empty DB
dc cp ~/wellness.dump postgres:/tmp/wellness.dump
dc exec postgres pg_restore -U wellness -d wellness --no-owner -j 4 /tmp/wellness.dump
dc exec postgres rm /tmp/wellness.dump && rm ~/wellness.dump

# Remove all dev/test accounts, including admin@demo.test, whose password is in
# the repo. Keeps the catalog. Prints users_left = 0 and the catalog counts.
dc exec -T postgres psql -U wellness -d wellness -v ON_ERROR_STOP=1 < sql/strip-dev-data.sql
```

---

## 4. Start everything

```bash
dc up -d --build          # first build ~5 min on the ARM VM
dc ps                     # api should become "healthy", cloudflared "running"
dc logs -f cloudflared    # look for "Registered tunnel connection" ×4
```

From anywhere:
```bash
curl https://wellness-api.glitchfy.com/health      # {"status":"ok",...}
```

Then take a first backup by hand, so you know R2 works before you rely on it:
```bash
dc run --rm backup now
dc run --rm backup list
```

### Point the app at it
Set `EXPO_PUBLIC_API_URL=https://wellness-api.glitchfy.com` for production builds of
`apps/wellness` (an `env` entry in its `eas.json` production profile, or an EAS
environment variable). The client already prefers that variable
(`apps/wellness/src/api/client.ts`).

### Create the real admin
Register through the app, then:
```bash
dc exec postgres psql -U wellness -d wellness -c "UPDATE users SET role='admin' WHERE email='<you>'"
```

---

## Day-to-day

**Deploy a new API version**
```bash
cd ~/wellness && git pull && cd infra
dc run --rm migrate       # only if packages/db/migrations changed; harmless otherwise
dc up -d --build api
```

**Deploy from your Mac instead of the server:** not set up; the server builds
from `git pull`, so push to `master` first.

**Logs:** `dc logs -f api` · **Status:** `dc ps` · **Disk:** `df -h /`

**Restore from a backup**
```bash
dc run --rm backup list                                     # pick a file
dc run --rm -v "$PWD":/out --entrypoint rclone backup copy r2:wellness-backups/backups/<file> /out/
dc stop api
dc exec postgres psql -U wellness -d postgres -c "DROP DATABASE wellness" -c "CREATE DATABASE wellness"
dc cp <file> postgres:/tmp/r.dump
dc exec postgres pg_restore -U wellness -d wellness --no-owner -j 4 /tmp/r.dump
dc start api
```
Practise this once before launch, into a scratch database name instead of
`wellness`, so you know the backups actually restore.

**Uptime alert (free):** add `https://wellness-api.glitchfy.com/health` to UptimeRobot or
Better Stack. Cloudflare's own health checks are a paid feature.

---

## Limits to know

- **One machine.** If the VM dies, restore the latest R2 dump onto a new one
  (sections 2–4, using the backup instead of your Mac's dump). That's up to 24h
  of data loss. For tighter coverage, add extra runs of `dc run --rm backup now`
  from the server's crontab (each is ~35 s and ~0.5 GB; lower `BACKUP_KEEP_DAYS`
  to stay inside R2's free 10 GB).
- **Scaling:** `dc up -d --scale api=3` works (cloudflared reaches every replica
  via Docker DNS). The real ceiling is Postgres on 4 ARM cores, which is plenty
  for launch traffic.
- **Rate limiting** keys on `CF-Connecting-IP` (set by Cloudflare, not
  spoofable through the tunnel); `BEHIND_CLOUDFLARE=true` turns that on.
  Don't set it on a server with a public port open.
- **Never open 5432/6379** in the Oracle security list. They're bound to
  loopback in compose; keep it that way.
