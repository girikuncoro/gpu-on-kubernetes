# gpu-on-kubernetes

## Heterogeneous accelerator nodes

This slice stands up a [kind](https://kind.sigs.k8s.io/) cluster and four
[KWOK](https://kwok.sigs.k8s.io/) nodes. KWOK (Kubernetes WithOut Kubelet)
keeps Node objects Ready without a real kubelet, so the API server shows
capacity the scheduler can count. Nothing here is a real GPU, TPU, device
plugin, or driver. Section 4 schedules one pause pod onto the GB300
node. This lab does not install a queue.

The four nodes:

| Node | Extended resource | What makes it this pool |
| --- | --- | --- |
| `nvidia-gb300` | `nvidia.com/gpu: 8` | label `nvidia.com/gpu.product=GB300` |
| `nvidia-b300` | `nvidia.com/gpu: 8` | label `nvidia.com/gpu.product=B300` |
| `amd-gpu` | `amd.com/gpu: 8` | the resource name itself |
| `google-tpu` | `google.com/tpu: 8` | the resource name itself |

GB300 and B300 share `nvidia.com/gpu` because a real NVIDIA device plugin
counts cards under that one name. The product is a label, the same idea as
GPU Feature Discovery's `nvidia.com/gpu.product`. AMD and TPU are different
devices, so they use different resource names. A pod that requests
`nvidia.com/gpu` can fit the NVIDIA nodes only.

Each node also has a small `cpu`, `memory`, and `pods` capacity. KWOK's
upstream `node-initialize` stage (in `stage-fast.yaml`) copies
`status.allocatable` when the object already has it. If that field is empty,
the stage fills `cpu: 1k`, `memory: 1Ti`, `pods: 1M` and does not add an
extended resource. Putting the numbers in the Node manifest is the upstream
mechanism. There is no extra controller.

You need Docker, [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation),
and kubectl. This was checked with kind v0.33.0 (node image v1.37.0),
kubectl v1.37.3, and KWOK v0.8.0.

### 1. Create the cluster

```bash
scripts/create-cluster.sh
```

This starts one kind control-plane container. That container is the only real
node. Its kubeconfig context is `kind-gpu-lab`.

### 2. Install KWOK

```bash
scripts/install-kwok.sh
```

This applies two upstream manifests:

- `kwok.yaml` from the KWOK v0.8.0 release: the controller. It only manages
  nodes annotated `kwok.x-k8s.io/node=fake`, so the kind node stays a normal
  node.
- `stage-fast.yaml`: the upstream node and pod stages, including
  `node-initialize`.

The controller pod should show `1/1 Running`. On some nested networks the kind
node cannot pull `registry.k8s.io` even when the host can. The script says so
and imports the image into the node.

### 3. Add the accelerator nodes

```bash
scripts/apply-nodes.sh
```

This applies `manifests/nodes/`. Each node has the KWOK annotation, the
upstream taint `kwok.x-k8s.io/node=fake:NoSchedule` (there is no kubelet to
run a pod), and the capacity above.

### What to look at

`kubectl get nodes -o wide` should show five Ready nodes:

- `gpu-lab-control-plane` with a real kubelet version (`v1.37.x` here). That
  row is kind, not an accelerator.
- `nvidia-gb300`, `nvidia-b300`, `amd-gpu`, and `google-tpu` with version
  `kwok-v0.8.0` and role `agent`. KWOK fills the internal IP, and the four
  fake nodes can show the same address. They are not separate machines.

`kubectl describe node nvidia-gb300` (and the other three names):

- **Conditions:** `Ready` is `True`. The message is KWOK's, "kubelet is posting ready status".
- **Labels:** `nvidia.com/gpu.product=GB300` on the GB300 node and `B300` on
  the B300 node. The AMD and TPU nodes do not carry that label.
- **Taints:** `kwok.x-k8s.io/node=fake:NoSchedule`.
- **Capacity / Allocatable:** `nvidia.com/gpu: 8` on both NVIDIA nodes,
  `amd.com/gpu: 8` on `amd-gpu`, `google.com/tpu: 8` on `google-tpu`. The
  control-plane node has none of those.

A compact view of the same numbers:

```bash
kubectl get nodes -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,PRODUCT:.metadata.labels.nvidia\.com/gpu\.product,NVIDIA:.status.allocatable.nvidia\.com/gpu,AMD:.status.allocatable.amd\.com/gpu,TPU:.status.allocatable.google\.com/tpu'
```

An empty cell means that node does not advertise that resource. Both NVIDIA
rows show NVIDIA `8` and different PRODUCT values. AMD shows AMD `8`. TPU
shows TPU `8`. The control-plane row is empty across those three columns.

kind's kube-proxy and kindnet DaemonSets tolerate every taint, so a copy of
each is scheduled onto the fake nodes. KWOK's pod stage then marks those
copies Running. They are not processes. The real kube-proxy and kindnet pods
are the ones on `gpu-lab-control-plane`.

### 4. Schedule one pod on GB300

```bash
kubectl apply -f manifests/pods/gb300-pause.yaml
kubectl get pod gb300-pause -o wide
```

`manifests/pods/gb300-pause.yaml` is one pause pod. It requests and limits
`nvidia.com/gpu: 1`, selects `nvidia.com/gpu.product=GB300`, and tolerates
`kwok.x-k8s.io/node=fake:NoSchedule`. The container is
`registry.k8s.io/pause:3.10`. KWOK marks the pod Running. There is still no
GPU.

The `NODE` column is `nvidia-gb300`.

The taint, the resource, and the product label do different jobs:

- The taint `kwok.x-k8s.io/node=fake:NoSchedule` is on every KWOK node,
  because that node has no kubelet. Without the toleration the scheduler
  will not place a pod there.
- The resource `nvidia.com/gpu` is what both NVIDIA nodes advertise. A
  request of 1 fits `nvidia-gb300` and `nvidia-b300`, and it does not fit
  `amd-gpu`, `google-tpu`, or the control plane.
- The product label is how this pod picks GB300 rather than B300. The
  resource name is shared, so `nodeSelector`
  `nvidia.com/gpu.product=GB300` is what excludes `nvidia-b300`.

This is the only pod this slice adds. It is not gang scheduling and it does
not install a queue.

### Tear down

```bash
scripts/teardown.sh
```

This deletes the kind cluster. The fake nodes live in that API server, so
they are deleted with it.
