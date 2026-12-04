# charts

Helm charts repository.

## Add as a Helm repo

```
helm repo add chipervault https://raw.githubusercontent.com/afis-abror/charts/main/packaged
helm repo update
helm search repo chipervault
```

## Install ChiperVault

```
helm install chipervault chipervault/chipervault -f values-prod.yaml
```

Default image: `afisme/chipervault:latest` (`pullPolicy: Always`).
Adjust `nodeAffinity.hostnames` / `nodeSelector` in your values file to pin
pods to specific worker nodes.

## Repo layout

```
charts/<chart>/        chart sources
packaged/              packaged .tgz + index.yaml (helm repo index)
```

## Release a new chart version

```
helm package charts/<chart> -d packaged
helm repo index packaged --url https://raw.githubusercontent.com/afis-abror/charts/main/packaged
git add . && git commit && git push
```

## Use from Rancher (Apps & Marketplace)

Cluster → Apps → Repositories → Create → type `http(s) URL` target:

```
https://raw.githubusercontent.com/afis-abror/charts/main/packaged
```

The chart then appears under Apps → Charts for one-click install/upgrade.
