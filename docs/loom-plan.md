# LOOM on melon — implementation plan (native NixOS/podman module)

Status: planned, not yet implemented (2026-11-29).

## Context

LOOM (https://gitlab.com/swiss-armed-forces/cyber-command/cea/loom) is the Swiss Armed Forces CEA's MIT-licensed offline document analysis platform: it ingests documents (Office, PDF, email, archives, images, OCR), extracts text/metadata, indexes them in Elasticsearch, stores originals in SeaweedFS (S3), and pipelines them through RabbitMQ. It has no authentication by design and no upgrade path (a new version = fresh deploy + re-index), so deployments pin one release tag.

Upstream deploys it only as a Kubernetes stack: single-node via `up.sh` (minikube + skaffold, which **builds ~17 images locally**) or a Helm chart on an existing cluster. melon runs podman (NixOS `oci-containers`), has no k8s, and already runs traefik + the full observability stack. The chosen approach is a **native NixOS module** that translates the Helm chart into podman containers pulling the published images from `registry.gitlab.com/swiss-armed-forces/cyber-command/cea/loom/<name>:<tag>` — no builds, no k8s, reusing melon's traefik/agenix/prometheus conventions.

### Decisions
- **Native NixOS module** (podman), not minikube/k3s.
- **AI disabled** — apply `charts/values-disable-ai-services.yaml` semantics (no Ollama; all five settings below).
- **Internal-only exposure** via melon's traefik: frontend at `loom.lc.brotherwolf.ca` plus admin UIs (`loom-api`, `loom-rabbit`, `loom-elasticsearch`, `loom-elasticvue`, `loom-s3`, `loom-seaweedfs`, `loom-tika`, `loom-gotenberg`, `loom-rspamd` on `*.lc.brotherwolf.ca`). No public router. LOOM's own traefik/prometheus/grafana/cert jobs are skipped.
- **Pin release tag 1.5.1** (latest, 2026-11-13).

### melon hardware (facter.json)
- 80 GiB RAM, Xeon E5-2690 v4, 64 threads, one 500 GiB virtio disk (already hosts immich/audiomuse/forgejo/etc.). Meets LOOM's 25Gi/8c minimum; **disk is the main risk** (~60 GiB images + ~145 GiB data on a shared 500 GiB disk).

## Design

One new module `generic/server/loom.nix` (audiomuse.nix-style, ~21 containers) on a dedicated podman network `loom-net` (subnet 10.89.3.0/24 — 10.89.1/2 taken), all host ports loopback-only (`127.0.0.1:PORT`), all images pinned `REG = registry.gitlab.com/swiss-armed-forces/cyber-command/cea/loom/<repo>:1.5.1`. Image repos needed: api, worker (reused by reaper/persister/beat), crawler, frontend, elasticsearch, rabbit, redis, seaweedfs, tika, gotenberg, rspamd, elasticvue.

### Container inventory (container name = hostname on loom-net)

| Container | Image | Host port → ctr | Data/config | Notes | Depends on |
|---|---|---|---|---|---|
| loom-frontend | frontend | 8180 → 80 | none | `ENVIRONMENT=production`, `API_BACKEND_URL=http://loom-api:8084` (nginx envsubst proxy — browser sees one origin) | api |
| loom-api | api | 8181 → 8084 | none | cmd `python -m uvicorn main:app --workers 4 --port 8084 --host 0.0.0.0` (chart default CPU limit 4); settings + archive-key env files | ES, rabbit, redis, redis-cache, filer |
| loom-worker | worker | none | ImageMagick-6 policy | `WORKER_TYPE=WORKER`, cmd `python main.py worker --loglevel INFO` | redis, redis-cache, ES, rabbit, filer |
| loom-reaper | worker | none | ImageMagick-6 policy | `WORKER_TYPE=REAPER` | redis, ES, rabbit |
| loom-persister | worker | none | ImageMagick-6 policy | `WORKER_TYPE=PERSISTER`, `--hostname loom-persister-0` (persister id parsed from hostname) | redis, ES |
| loom-beat | worker | none | none | `WORKER_TYPE=BEAT`, cmd `python main.py beat --loglevel DEBUG`, heartbeat `/tmp/beat_heartbeat` | redis, redis-cache |
| loom-crawler | crawler | none | none | `CRAWLER_TYPE=S3_CRAWLER`, image CMD | filer/S3, redis |
| loom-elasticsearch | elasticsearch | 8184 → 9200 | `/var/lib/loom/elasticsearch` (1000:1000) | `NODE_NAME=loom-elasticsearch`, `ES_JAVA_OPTS=-Xms4g -Xmx4g` under `--memory=8g`; generated elasticsearch.yml (single-node, security off, CORS `*`, `action.auto_create_index: false`, `http.max_content_length: 1024mb`) | net init |
| loom-rabbit | rabbit | 8182 → 15672, 8183 → 5672 | `/var/lib/loom/rabbit` | `--hostname loom-rabbit` (stable node name); generated rabbitmq.conf (watermark absolute for 3Gi limit, `max_message_size 536870912`, `consumer_timeout 86700000`); `--stop-timeout=90` | net init |
| loom-redis / loom-redis-cache / loom-redis-filer | redis | 8192 / 8193 / 8194 → 6379 | `/var/lib/loom/redis{, -cache, -filer}` | generated redis.conf (`maxmemory 943718400`, `maxmemory-policy volatile-ttl`, `appendonly yes`, `protected-mode no`, **non-loopback bind** — verify) | net init |
| loom-seaweedfs-master | seaweedfs | 8195 → 9333 | `/var/lib/loom/seaweedfs/master` (1000:1000) | `weed master -ip=loom-seaweedfs-master -ip.bind=0.0.0.0 -port=9333 -mdir=/data -defaultReplication=001 -volumeSizeLimitMB=1024` | net init |
| loom-seaweedfs-volume-0 / -1 | seaweedfs | 8196 → 8080 / none | `/var/lib/loom/seaweedfs/volume-{0,1}` (1000:1000) | 2 volume servers (chart `volume.replicaCount: 2`, replication 001); `-mserver=loom-seaweedfs-master:9333 -dataCenter=loom -rack=loom -minFreeSpace=2048MB` | master |
| loom-seaweedfs-filer | seaweedfs | 8186 → 8333 (S3), 8197 → 8888 (filer) | generated filer.toml + s3.json; metadata in redis-filer | `weed filer ... -s3 -s3.port=8333 -s3.config=/etc/seaweedfs/s3.json`; `--stop-timeout=180` | master, volumes, redis-filer |
| loom-seaweedfs-admin | seaweedfs | 8187 → 23646 | none | `weed admin -port=23646 -masters=loom-seaweedfs-master:9333` | master |
| loom-tika | tika | 8188 → 9998 | generated tika-config.xml, ImageMagick policy; `--tmpfs /tmp:rw,size=1536m,mode=1777` | uid/gid 35002; entrypoint override running the chart's exact java command (forked heap 3174m, server heap 512m) | net init |
| loom-gotenberg | gotenberg | 8189 → 3000 | none | `GOMEMLIMIT` + the chart's hardening env (`*_DENY_PUBLIC_IPS=true`, `*_DENY_PRIVATE_IPS=true`, `CHROMIUM_DISABLE_JAVASCRIPT=true`, `API_ENABLE_DEBUG_ROUTE=false`) | net init |
| loom-rspamd | rspamd | 8190 → 11334 (controller), 8191 → 11333 (worker) | generated worker-normal.inc, worker-controller.inc, hfilter.conf → `/etc/rspamd/local.d/` | one container, both worker types (chart's rspamd + rspamd-worker) | net init |
| loom-elasticvue | elasticvue | 8185 → 8080 | generated `default_clusters.json` → nginx html | preconfigured cluster `https://loom-elasticsearch.lc.brotherwolf.ca` | elasticsearch |

Memory limits via `extraOptions = ["--memory=..."]` per chart values (api/worker/reaper 4Gi, persister 2Gi, ES 8Gi, rabbit 3Gi, redis 1500Mi each, tika 6Gi, gotenberg 2Gi, filer 2Gi, frontend/beat/elasticvue 500Mi, crawler 1.5Gi, seaweedfs master/volume/admin 512Mi/1.5Gi/256Mi) — total ~46Gi on 80Gi box, fine with melon's oomd; ES heap is pinned explicitly so the 8Gi limit doesn't mislead the JVM. Tune via module options.

### Settings env file (non-secret, `pkgs.writeText`, given to all app containers via `environmentFiles`)

Mirrors `charts/templates/common/settings-configMap.yaml` with self-consistent names: `ENVIRONMENT=production`, `DOMAIN=loom`, `es_host=http://loom-elasticsearch:9200`, `rabbit_mq_management_host=http://guest:guest@loom-rabbit:15672`, `celery_broker_host=amqp://loom-rabbit:5672`, `celery_backend_host=redis://loom-redis:6379/0?protocol=3`, `redis_cache_host=redis://loom-redis-cache:6379/0?protocol=3`, `tika_server_host=http://loom-tika:9998`, `rspam_host=http://loom-rspamd:11333`, `api_host=http://loom-api:8084`, `ws_host=ws://loom-api:8084`, `imap_host` (unused, kept for parity), `s3_host=loom-seaweedfs-filer:8333`, `gotenberg_host=http://loom-gotenberg:3000`, `seaweedfs_master_host=http://loom-seaweedfs-master:9333`, `file_storage__host`/`lazybytes_storage__host`/`intake_storage__host=loom-seaweedfs-filer:8333`, `tika_timeout_seconds=300`, `persister_total=1`.

**Disable-AI settings — all FIVE from `charts/values-disable-ai-services.yaml`** (no Ollama container; the two language-detection skips matter most — without them every PDF/image waits out `TIKA_MAX_RETRIES` backoff before OCR):

```
skip_embedding_while_indexing=true
skip_auto_tag_file_while_indexing=true
skip_ocr_language_detection_while_indexing=true
skip_language_detection_while_indexing=true
```

(Summarize/image-description/translate already default to skipped in the backend; on-demand AI chat/RAG will fail with no LLM — that is the intended effect of the chart's disable-AI profile, documented in the post-deploy docs/loom.md.)

### Init jobs + archive key

Chart Helm hooks → oneshot systemd units named `podman-loom-*` **deliberately** (tests/vm-test-module.nix:35 suppresses `^(podman|docker)-.*\.(service|timer)$`, so CI VMs boot without pulling images):
- `podman-loom-es-init`: waits for ES on 127.0.0.1:8184, then `podman run --rm --network=loom-net --env-file <settings> <REG>/api:1.5.1 -c 'python -m common.scripts.init_elasticsearch'`.
- `podman-loom-s3-init`: same shape, waits for filer S3 8186, runs `python -m common.scripts.init_s3` (creates file/lazybytes/intake buckets).
- Backend containers get `after`/`wants` on both init units (Helm hooks don't block pods forever; match that).

Archive key: `age.secrets.loom-env = { file = secretsDir + /loom-env.age; owner="root"; group="root"; mode="0400"; }` containing `archive_enc_master_key=<64 hex chars>` (`openssl rand -hex 32`), consumed by api/worker/reaper/persister as a second `environmentFiles` entry. Add `"loom-env.age" = { publicKeys = users ++ systems; armor = true; };` to `secrets/secrets.nix` and create with the CLAUDE.md agenix command. **Never rotate casually** — old archives become unreadable; back the plaintext up with the data.

Other chart credentials stay at chart defaults (rabbit guest/guest, redis unauthenticated, anonymous S3 identity) because everything is loopback/internal-only; if exposure ever widens, these become real secrets.

### Network, ordering, recovery

- `systemd.services.init-loom-network`: oneshot `podman network inspect loom-net || podman network create loom-net --subnet 10.89.3.0/24` (blunderbase/audiomuse pattern), `wantedBy = [ "multi-user.target" ]`. All containers `--network=loom-net` + after/requires it. Existing podman UDP/53 aardvark-DNS firewall rule covers it.
- `dependsOn` gives ordering only → `ExecStartPre` wait scripts on host loopback ports (audiomuse `waitForPostgres` pattern): redis `nc -z 127.0.0.1 8192`, ES `curl -fsS http://127.0.0.1:8184`, rabbit `nc -z 127.0.0.1 8182`, filer `nc -z 127.0.0.1 8186`.
- `upholds` on the ES/rabbit units requeue dependency-failed app containers (audiomuse 2026-11-03 lesson — place on the DB/infra unit).
- tmpfiles: `d /var/lib/loom 0755 root root -`; ES + seaweedfs data dirs `0750 1000 1000`; rabbit/redis dirs root-owned (entrypoints chown). Boot sysctl `vm.max_map_count = 262144` for ES.
- Generated config files: repo style is `pkgs.writeText` bind mounts (audiomuse pgHba), not `environment.etc`.

### Traefik targets (`generic/server/traefik-targets.nix`, one entry per hostname)

`loom` → 8180 (health `/`), `loom-api` → 8181 (health `/docs`), `loom-rabbit` → 8182, `loom-elasticsearch` → 8184, `loom-elasticvue` → 8185, `loom-s3` → 8186, `loom-seaweedfs` → 8187, `loom-tika` → 8188 (health `/tika`), `loom-gotenberg` → 8189 (health `/health`), `loom-rspamd` → 8190. All `{ inherit (config.services.loom) enable; port = config.services.loom.ports.<name>; }` + healthChecks only where verified (omit on rabbit/s3/rspamd until status codes confirmed — traefik marks unhealthy backends 503). traefik-dynamic.nix auto-adds `internal-only@file` (RFC1918 allowlist) + `security-headers@file` + LE cert per Host. **No public targets.**

DNS (outside repo): if `*.lc.brotherwolf.ca` isn't a wildcard, create the 10 DNS-only records pointing at melon. Never Cloudflare-proxy these — proxying presents Cloudflare source IPs and internal-only blocks them all.

## Files to change

- `generic/server/loom.nix` — new module (`services.loom` options: `enable` default true, `imageTag = "1.5.1"`, `dataDir = "/var/lib/loom"`, per-service ports)
- `generic/server/all.nix` — add `./loom.nix`
- `generic/server/traefik-targets.nix` — 10 `loom*` entries
- `secrets/secrets.nix` + new `secrets/loom-env.age` — agenix secret
- `tests/vm-test.nix` — add `|loom` to the offCheck regex (vm-test.nix:155) so a suppression regression is caught
- `docs/loom.md` — new (post-deploy): hostnames, ports, start order, init units, archive-key warning, data paths/backup set, AI-disabled behavior, pinned tag + no-upgrade-path note

No changes to flake.nix, podman.nix, server.nix, traefik-dynamic.nix, or CI workflows — the module flows through `all.nix`, targets flow through `traefik-targets.nix`, `podman-*` naming keeps the VM tests green.

## Phases (each ends with a build gate)

- **M0 — Pre-flight (no code):** melon free RAM/disk (`free -g`, `df -h /var/lib`; need ~25Gi RAM + ~200Gi disk headroom), no listeners on 8180-8197, anonymous pulls of all 12 image repos work, DNS provisioning method confirmed.
- **M1 — Skeleton:** loom.nix options + imports + sysctl + tmpfiles + loom-net init + settings env file + traefik targets + secret (create loom-env.age). Gate: `nixos-rebuild build --flake .#melon`, `nix flake check`.
- **M2 — Infrastructure:** ES, rabbit, 3× redis, seaweedfs (master/2×volume/filer/admin). Gate: build + switch; `curl 127.0.0.1:8184/_cluster/health`, rabbit `/api/overview`, `redis-cli -p 8192 ping`, S3 list on 8186; `systemctl --failed` empty.
- **M3 — Init + backend:** es-init/s3-init oneshots, api/worker/reaper/persister/beat/crawler with env files + waits + upholds. Gate: switch; init units succeed; buckets/indices exist; `curl 127.0.0.1:8181/docs`; celery `inspect ping`.
- **M4 — Processing + UI:** tika, gotenberg, rspamd, elasticvue, frontend; enable all traefik targets. Gate: switch; `/health`, `/tika` up; `https://loom.lc.brotherwolf.ca` loads from a LAN client; upload a PDF and watch worker → ES/S3 (`_cat/indices`).
- **M5 — Hardening + docs:** optional tika /tmp sweeper timer (`podman-loom-tika-reaper.timer`, names VM-safe), docs/loom.md, offCheck `|loom`, final CI run + reboot idempotency check.

## Verification

- Build: `nixos-rebuild build --flake .#melon` (what CI does) on melon; `nix flake check`; VM smoke/state/transition tests stay green (all LOOM units suppressed by name).
- After switch: `podman ps` shows all 21 containers; `systemctl --failed` empty; ES cluster health not red (single-node yellow is expected — if replicas are the cause, set `es_number_of_replicas=0` in the settings env); rabbit overview 200; S3 buckets listed; `/docs` 200.
- End-to-end: from a LAN client, open `https://loom.lc.brotherwolf.ca`, upload a test PDF, confirm indexing in `_cat/indices` and search results; elasticvue connects to its preconfigured cluster.
- Secret hygiene: value only in `/run/agenix/loom-env` (0400 root), never in the Nix store.
- Restart/reboot: `systemctl restart podman-loom-api` and a full reboot come up clean (stable rabbit node name, no stale locks).

## Risks / open items (check at implementation)

- **Disk**: ~145Gi data + ~60Gi images on the shared 500Gi disk — M0 gate; ES turns indices read-only above its disk watermark.
- **RAM**: ~46Gi limits + existing services on 80Gi — M0 gate; tune via options; oomd exists.
- Yara rules configmap (chart `common/yara-rules-configMap.yaml`) — confirm where it mounts and whether the worker image ships default rules; replicate if required.
- Redis bind semantics (config must not stay loopback), rabbit guest remote login with shipped image, S3/rspamd/rabbit health-check status codes, Tika uid 35002 + entrypoint override, ES cgroup/heap behavior — verify during M2/M4.
- Upgrades: pinned tag; a version bump is a fresh deploy + re-index (document in docs/loom.md); backup set = `/var/lib/loom` + `secrets/loom-env.age`.
