# ChiperVault Helm Chart

3-node (default) Raft HA cluster. StatefulSet ordinal drives per-node
identity: ordinal 0 bootstraps the vault and writes Shamir shares to a
shared ReadWriteMany PVC; every other pod mounts the same file for
auto-unseal and joins the cluster as a learner — the membership autopilot
promotes it to a voter once replication is stable.

## Prerequisites

- Storage class with `ReadWriteMany` support for the shares PVC
  (NFS, EFS, CephFS, ...). Per-pod data (`data` PVC) only needs RWO.
- License secret: `kubectl create secret generic chipervault-license --from-file=license.pem=./license.pem`
- Default image: `afisme/chipervault:latest` (`imagePullPolicy: Always`).
  Override repository/tag via `--set image.repository=... --set image.tag=...`.
- Node selection (`values.yaml`): `nodeAffinity.hostnames` = hostname
  allow-list; `nodeAffinity.extra` = raw nodeAffinity terms; `nodeSelector`
  = plain labels. Empty default = schedule anywhere.

## Install

    helm install chipervault ./charts/chipervault -f values-prod.yaml

Single-node (no HA, `sync_log_writes` forced recommended):

    helm install chipervault ./charts/chipervault --set replicaCount=1 --set raft.syncLogWrites=true

## API access

Leader-pinned through haproxy (default) on service port 9191; stats on 8404.

## Upgrading replicas

Adding replicas (`--set replicaCount=4`) re-runs the StatefulSet scale-out:
the new pod joins as a learner and is promoted automatically. Removing
replicas requires removing the member from raft first (admin API
`DELETE /api/v1/cluster/raft/members`) before scaling the StatefulSet down.
