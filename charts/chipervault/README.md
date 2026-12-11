# ChiperVault Helm Chart

3-node (default) Raft HA cluster. StatefulSet ordinal drives per-node
identity: ordinal 0 bootstraps the vault once and promotes the Shamir
shares into the `<fullname>-shares` k8s Secret; every node — including 0
on restart — auto-unseals from that Secret and joins the cluster as a
learner. The membership autopilot promotes it to a voter once replication
is stable.

## Prerequisites

- Any RWO storage class works: shares live in a k8s Secret, not a volume.
  No ReadWriteMany requirement. Check yours: `kubectl get sc`.
- License secret (create before installing, see step 2).
- Default image: `afisme/chipervault:latest` (`imagePullPolicy: Always`).
  Override repository/tag via `--set image.repository=... --set image.tag=...`.
- Node selection (`values.yaml`): `nodeAffinity.hostnames` = hostname
  allow-list; `nodeAffinity.extra` = raw nodeAffinity terms; `nodeSelector`
  = plain labels. Empty default = schedule anywhere.

## Install

### 1. Add the Helm repo

    helm repo add chipervault https://raw.githubusercontent.com/afis-abror/charts/main
    helm repo update
    helm search repo chipervault

### 2. Create namespace, license and image-pull secrets

    kubectl create namespace chipervault

    # License (required):
    kubectl -n chipervault create secret generic chipervault-license \
      --from-file=license.pem=./licenses/client/trial_cert.pem

    # Registry credentials (required for a private image registry):
    kubectl -n chipervault create secret docker-registry regcred \
      --docker-server=registry.example.com \
      --docker-username=... \
      --docker-password=...

### 3. Prepare a values file

`values-prod.yaml`:

```yaml
replicaCount: 3   # default; pods schedule on any node unless constrained

image:
  repository: afisme/chipervault
  tag: "latest"
  pullPolicy: Always

storage:
  dataVolumeClass: upcloud-block-storage-maxiops   # your RWO storage class
  dataVolumeSize: 10Gi

# Pin pods to specific worker nodes (kubernetes.io/hostname values):
nodeAffinity:
  hostnames:
    - worker-node-1
    - worker-node-2
    - worker-node-3
```

### 4. Install

    helm install chipervault chipervault/chipervault \
      -n chipervault -f values-prod.yaml

### 5. Watch the bootstrap

    kubectl -n chipervault get pods -w

What happens (chart >= 0.1.5):

1. `chipervault-0` main container bootstraps the vault **in-process with raft
   enabled** — the CMK becomes part of the raft log that followers replicate
   (same as the sim `docker-compose` topology). Its init container is a no-op.
2. Replicas' init containers wait until ordinal 0 answers
   `/api/v1/cluster/info` (HTTP 200) **and** the shares Secret
   `<fullname>-shares` is populated, then start and auto-unseal from the
   Secret.
3. The membership autopilot promotes learners to voters `[1,2,3]`.
4. haproxy routes only to `sealed:false && is_leader:true` nodes.

First convergence takes ~2–4 minutes (PVC provisioning + image pull +
election + database sync). Expect **zero restarts** on the vault pods;
earlier charts raced the first unseal and required a manual unseal — no
longer needed.

### 6. Verify

    kubectl -n chipervault exec chipervault-0 -- \
      curl -s http://localhost:9191/api/v1/cluster/info
    # {"sealed":false,"is_leader":true,...}

    # via the Service (leader-pinned):
    kubectl -n chipervault run t --rm -i --restart=Never \
      --image=curlimages/curl:8.11.1 -- \
      curl -s http://chipervault.chipervault.svc:9191/api/v1/cluster/info

## Access

- API/UI: leader-pinned through haproxy — `service/chipervault` port 9191.
  Local test: `kubectl -n chipervault port-forward svc/chipervault 9191:9191`
- HAProxy stats: port 8404 (configurable in values).

## Operations

### Uninstall (destroys the CMK — all encrypted data becomes unreadable)

    helm uninstall chipervault -n chipervault
    kubectl -n chipervault delete pvc -l app.kubernetes.io/name=chipervault   # CMK/raft data
    kubectl -n chipervault delete secret chipervault-shares                   # Shamir shares

### Scale out

`helm upgrade ... --set replicaCount=4` — the new pod joins as a learner and
is promoted automatically.

### Scale in

Remove the member from raft first (admin API
`DELETE /api/v1/cluster/raft/members`), then scale the StatefulSet down.

### Failover test

Verify the cluster survives leader loss with zero downtime. haproxy routes
only to `sealed:false && is_leader:true` nodes and re-resolves pod DNS every
second (chart >= 0.1.10), so a restarted pod rejoins automatically.

    # 1. Find the current leader:
    for n in 0 1 2; do
      echo -n "node$n: "
      kubectl -n chipervault exec chipervault-$n -- \
        curl -s http://localhost:9191/api/v1/cluster/info
      echo
    done
    # nodeX: {"sealed":false,...,"is_leader":true}

    # 2. Delete the leader pod:
    kubectl -n chipervault delete pod chipervault-X

    # 3. Immediately check the API through the LoadBalancer — a surviving
    #    node takes over within one election timeout (~1.5-3s + haproxy
    #    check interval); LB answers 200 throughout:
    curl -s http://<LB-IP>:9191/api/v1/cluster/info
    # {"sealed":false,...,"is_leader":true}   <- a new leader

    # 4. Watch the deleted pod come back and rejoin as a learner, then be
    #    promoted back to voter by the autopilot (~2 minutes):
    kubectl -n chipervault get pods -w

    # 5. Confirm three voters again:
    for n in 0 1 2; do
      echo -n "node$n: "
      kubectl -n chipervault exec chipervault-$n -- \
        curl -s http://localhost:9191/api/v1/cluster/info
      echo
    done

Expected result: API never returns 503 during the whole cycle; only brief
503s would appear if ALL nodes were down at once.

What makes this work:

- raft elects a new leader from the remaining voters (quorum 2 of 3)
- the restarted pod re-registers as a learner and replays/syncs the raft
  log (CMK included — bootstrap wrote it through raft)
- haproxy `resolvers k8s` + `init-addr none` re-resolve the pod's NEW IP
  after restart (static resolution once at startup was the cause of the
  permanent 503 after leader deletion in charts < 0.1.10)

## Extra environment variables

Anything in `docs/CONFIG_ENV.md` (`EP_*`) can be passed through with
`extraEnv` — appended verbatim to the vault container, after the chart's own
values (chart keys above win):

```yaml
extraEnv:
  - name: EP_PROXY__LISTEN
    value: "0.0.0.0:8443"
  - name: EP_ENCRYPTION__HSM__ENABLED
    value: "false"
  - name: EP_AUDIT__LOG_PATH
    value: /var/run/chipervault/audit.log
  - name: MY_SECRET            # valueFrom works too
    valueFrom:
      secretKeyRef:
        name: my-secret
        key: token
```

    helm install ... --set 'extraEnv[0].name=EP_PROXY__LISTEN' \
      --set 'extraEnv[0].value=0.0.0.0:8443'

### Common `EP_*` groups (full list in `docs/CONFIG_ENV.md`)

| Prefix | Area |
|---|---|
| `EP_LOG__*` | log level/format/vendor |
| `EP_SERVER__*` | HTTP listen, metrics, cookies |
| `EP_STORAGE__*` | driver, data dir, cache, search, raft |
| `EP_STORAGE__RAFT__*` | raft node id, seeds, TLS, timings |
| `EP_PROXY__*` | proxy listener/upstreams |
| `EP_ENCRYPTION__*` | KEK/CMK, HSM |
| `EP_OAUTH__*` | OAuth providers (e.g. `EP_OAUTH__MICROSOFT__*`) |
| `EP_AUDIT__*`, `EP_TRACING__*`, `EP_MIGRATION__*`, `EP_LICENSE__*`, `EP_GOSSIP__*`, `EP_MODEL__*` | other subsystems |

Precedence: `extraEnv` entries are appended after the chart's built-in env,
so chart-managed keys (ports, raft identity, drivers) win — use `extraEnv`
for keys the chart does not manage.

## Repo maintenance

Repackage after editing the chart:

    helm package charts/chipervault -d packaged
    cp packaged/chipervault-0.1.0.tgz .
    helm repo index . --url https://raw.githubusercontent.com/afis-abror/charts/main
    helm repo index packaged --url https://raw.githubusercontent.com/afis-abror/charts/main/packaged
    git add . && git commit && git push

## Rancher

- **Apps & Marketplace**: cluster → Apps → Repositories → Create →
  `http(s) URL` → `https://raw.githubusercontent.com/afis-abror/charts/main`
  (branch `main`). The chart appears under Apps → Charts.
- **Fleet**: point a GitRepo at this repo — `fleet.yaml` in the repo root
  renders `charts/chipervault` directly.

## All overrides via `--set` (no values file needed)

Every option in `values.yaml` is overridable on the command line.

Image & registry:

    --set image.repository=afisme/chipervault --set image.tag=latest --set image.pullPolicy=Always
    --set imagePullSecrets[0].name=regcred

Cluster size:

    --set replicaCount=3                     # 1 = standalone (add --set raft.syncLogWrites=true)
    --set podAntiAffinity.enabled=false      # allow 2 pods on one node (2-node clusters)

Node selection (default OFF — pods go to any node):

    --set nodeAffinity.enabled=true --set nodeAffinity.hostnames={a,b}   # pin to nodes a, b
    --set nodeSelector.disk=ssd                                          # by label
    --set 'tolerations[0].key=dedicated' --set 'tolerations[0].operator=Exists'

Storage (per-pod data PVC; default 1Gi, class `longhorn`):

    --set storage.dataVolumeSize=10Gi
    --set storage.dataVolumeClass=upcloud-block-storage-maxiops   # or "" for cluster default

ha proxy:

    --set haproxy.enabled=false              # disable leader-pinned routing entirely
    --set haproxy.replicas=2
    --set haproxy.service.type=LoadBalancer --set haproxy.service.port=80
    # UpCloud: the free "essentials" LB plan is the chart default
    # (the CCM's implicit default is the paid "development" plan).
    --set haproxy.stats.enabled=false
    --set haproxy.checkIntervalSeconds=5

Server:

    --set server.httpPort=9191
    --set server.metricsEnabled=false
    --set server.cookieSecure=false          # for plain-HTTP behind non-TLS LB.
                                             # Default: false (session cookie would be
                                             # dropped by browsers over plain HTTP with
                                             # __Host-auth_token + Secure otherwise).
                                             # Set true when serving over HTTPS.

Raft tuning:

    --set raft.port=9300
    --set raft.heartbeatIntervalMs=250 --set raft.electionTimeoutMinMs=750 --set raft.electionTimeoutMaxMs=1500
    --set raft.snapshotThreshold=500 --set raft.compression=zstd
    --set raft.syncLogWrites=true            # single-node durability
    --set raft.selfRegisterTimeoutSecs=300

Bootstrap & timeouts:

    --set bootstrap.sharesTotal=5 --set bootstrap.sharesThreshold=3
    --set quorumWaitTimeoutSecs=300 --set initialSyncTimeoutSecs=300

Root password (first unseal only; prefer an existing secret):

    --set rootPassword=changeme
    --set rootPasswordExistingSecret=my-rootpass --set rootPasswordSecretKey=ROOT_PASS

License:

    --set license.existingSecret=my-license --set license.secretKey=tls.crt

Resources & pods:

    --set resources.requests.cpu=250m --set resources.requests.memory=256Mi --set resources.limits.memory=1Gi
    --set podAnnotations.prometheus\.io/scrape=true
    --set podSecurityContext.runAsUser=1000
    --set priorityClassName=system-cluster-critical
    --set serviceAccount.create=true --set serviceAccount.name=cv
    --set logLevel=debug --set logFormat=json
    --set nameOverride=cv --set fullnameOverride=my-vault

Full example — 3 nodes pinned, custom image, S3 volume storage, root
password, log level (S3 creds via extraEnv; see `docs/CONFIG_ENV.md`
`EP_STORAGE__VOLUME__S3__*`):

    helm install chipervault chipervault/chipervault -n chipervault \
      --set replicaCount=3 \
      --set nodeAffinity.enabled=true --set nodeAffinity.hostnames={node-a,node-b,node-c} \
      --set storage.dataVolumeSize=50Gi --set storage.dataVolumeClass=upcloud-block-storage-maxiops \
      --set haproxy.service.type=LoadBalancer \
      --set image.repository=afisme/chipervault --set image.tag=0.1.11 --set image.pullPolicy=Always \
      --set rootPassword='S3cure-R00t-Pass!' \
      --set logLevel=debug --set logFormat=json \
      --set extraEnv[0].name=EP_STORAGE__VOLUME__DRIVER --set extraEnv[0].value=s3 \
      --set extraEnv[1].name=EP_STORAGE__VOLUME__S3__ENDPOINT --set extraEnv[1].value=https://s3.us-east-1.amazonaws.com \
      --set extraEnv[2].name=EP_STORAGE__VOLUME__S3__BUCKET --set extraEnv[2].value=my-bucket \
      --set extraEnv[3].name=EP_STORAGE__VOLUME__S3__REGION --set extraEnv[3].value=us-east-1 \
      --set extraEnv[4].name=EP_STORAGE__VOLUME__S3__ACCESS_KEY_ID --set extraEnv[4].value=AKIA... \
      --set extraEnv[5].name=EP_STORAGE__VOLUME__S3__SECRET_ACCESS_KEY --set extraEnv[5].value='wJalr...'

Production tip: keep S3 credentials out of the shell — put them in
`extraEnv` with `valueFrom.secretKeyRef` in a values file instead:

```yaml
extraEnv:
  - name: EP_STORAGE__VOLUME__S3__ACCESS_KEY_ID
    valueFrom:
      secretKeyRef: { name: s3-creds, key: access-key }
  - name: EP_STORAGE__VOLUME__S3__SECRET_ACCESS_KEY
    valueFrom:
      secretKeyRef: { name: s3-creds, key: secret-key }
```
