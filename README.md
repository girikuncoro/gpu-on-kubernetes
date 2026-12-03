# gpu-on-kubernetes

## Heterogeneous accelerator nodes

This repo stands up three [kind](https://kind.sigs.k8s.io/) clusters
(`nebius-gpu-labs`, `coreweave-gpu-labs`, and `onprem-gpu-labs`), each with
nine [KWOK](https://kwok.sigs.k8s.io/) accelerator nodes. KWOK (Kubernetes
WithOut Kubelet) keeps Node objects Ready without a real kubelet, so the API
server shows capacity the scheduler can count. Nothing here is a real GPU,
TPU, device plugin, or driver. Section 4 schedules one pause pod onto the
GB300 node. Section 5 claims one GB300 device with DRA. Section 6 runs one
JobSet gang. Section 7 adds two Kueue queues. Section 8 places a JobSet
inside one NVLink domain. Section 9 runs a simulated inference server with
LeaderWorkerSet. Section 10 schedules one pause pod onto the TPU node.
Section 11 records an NVLink failure. Section 12 sets up `training` and
`inference` Kueue queues with sample jobs across all three clusters.
Section 13 runs a local floor-plan dashboard across all three clusters.

The four base accelerator nodes (five more KWOK GB300 nodes cover rack/NVLink
domains and an NVLink failure, all applied together in section 3):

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
kubectl, and Python 3 (for the dashboard). This was checked with kind v0.33.0
(node image v1.37.0), kubectl v1.37.3, and KWOK v0.8.0.

### 1. Create the clusters

```bash
scripts/create-cluster.sh
```

With no argument this starts three kind clusters. The provider is the
cluster. Driver names stay `gpu.nvidia.kuncoro.io`, `gpu.amd.kuncoro.io`,
and `tpu.google.kuncoro.io`.

| Cluster | Context |
| --- | --- |
| `nebius-gpu-labs` | `kind-nebius-gpu-labs` |
| `coreweave-gpu-labs` | `kind-coreweave-gpu-labs` |
| `onprem-gpu-labs` | `kind-onprem-gpu-labs` |

Pass one name to create only that cluster: `scripts/create-cluster.sh nebius-gpu-labs`.
Each cluster's only real node is its control plane. `scripts/install-kwok.sh`
and `scripts/apply-nodes.sh` take the same optional name and otherwise run
on all three in order, leaving kubectl's current context on
`kind-onprem-gpu-labs`. `scripts/install-jobset.sh` and `scripts/install-lws.sh`
default to `nebius-gpu-labs` and switch kubectl to `kind-nebius-gpu-labs`.
`scripts/install-kueue.sh` with no argument installs Kueue, the training and
inference queues, and the sample jobs on all three, also ending on
`kind-onprem-gpu-labs`.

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

With no argument this runs on all three clusters in order and leaves kubectl
on `kind-onprem-gpu-labs` (pass a cluster name to target one cluster). On
each cluster it applies:

- `manifests/nodes/` (the four base chip nodes)
- `manifests/topology/nodes.yaml` (`gpu-rack-a-a1-0`, `gpu-rack-a-a1-1`,
  `gpu-rack-a-a2-0`, `gpu-rack-b-b1-0`)
- `manifests/failures/nodes.yaml` (`gpu-rack-c-c1-0`)
- `manifests/dra/deviceclasses.yaml`
- All ResourceSlices: `manifests/dra/resourceslices.yaml`,
  `manifests/topology/slices.yaml`, and `manifests/failures/slices.yaml`

Every KWOK node has the `kwok.x-k8s.io/node=fake` annotation, the upstream
taint `kwok.x-k8s.io/node=fake:NoSchedule` (there is no kubelet to run a
pod), and its capacity. `gpu-rack-c-c1-0` also carries condition
`NVLinkError=True` and taint `nvlink.kuncoro.io/error=true:NoSchedule`.

### What to look at

`kubectl --context kind-nebius-gpu-labs get nodes -o wide` (or
`kind-coreweave-gpu-labs` / `kind-onprem-gpu-labs`) should show 10 Ready
nodes per cluster:

- `<cluster>-control-plane` with a real kubelet version (`v1.37.x` here). That
  row is kind, not an accelerator.
- The 4 base chip nodes: `nvidia-gb300`, `nvidia-b300`, `amd-gpu`, and
  `google-tpu`.
- The 4 rack-a and rack-b NVLink nodes: `gpu-rack-a-a1-0`, `gpu-rack-a-a1-1`,
  `gpu-rack-a-a2-0`, and `gpu-rack-b-b1-0`.
- The rack-c NVLink-failure node: `gpu-rack-c-c1-0`.

All 9 KWOK nodes show version `kwok-v0.8.0` and role `agent`. KWOK fills the
internal IP, and the fake nodes can show the same address. They are not
separate machines.

`kubectl --context kind-nebius-gpu-labs describe node nvidia-gb300` (and the
other nodes):

- **Conditions:** `Ready` is `True` with KWOK's message, "kubelet is posting
  ready status". `gpu-rack-c-c1-0` also has `NVLinkError=True`.
- **Labels:** `nvidia.com/gpu.product=GB300` on `nvidia-gb300` and the five
  rack nodes, `B300` on `nvidia-b300`, and absent on `amd-gpu` and
  `google-tpu`. The five rack nodes also carry `topology.kuncoro.io/rack` and
  `topology.kuncoro.io/nvlink`.
- **Taints:** `kwok.x-k8s.io/node=fake:NoSchedule` on all 9 KWOK nodes, plus
  `nvlink.kuncoro.io/error=true:NoSchedule` on `gpu-rack-c-c1-0`.
- **Capacity / Allocatable:** `nvidia.com/gpu: 8` on `nvidia-gb300` and
  `nvidia-b300`, `nvidia.com/gpu: 1` on the five rack nodes, `amd.com/gpu: 8`
  on `amd-gpu`, and `google.com/tpu: 8` on `google-tpu`. The control-plane
  node has none of those. (In DRA ResourceSlices, the two `a1` nodes publish
  2 GB300 devices each, and `a2-0`, `b1-0`, and `c1-0` publish 1 each.)

A compact view of the same numbers:

```bash
kubectl --context kind-nebius-gpu-labs get nodes -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,PRODUCT:.metadata.labels.nvidia\.com/gpu\.product,NVIDIA:.status.allocatable.nvidia\.com/gpu,AMD:.status.allocatable.amd\.com/gpu,TPU:.status.allocatable.google\.com/tpu'
```

An empty cell means that node does not advertise that resource. `nvidia-gb300`
and `nvidia-b300` show NVIDIA `8` with different PRODUCT values, and the five
rack nodes show NVIDIA `1` with PRODUCT `GB300`. AMD shows AMD `8`. TPU shows
TPU `8`. The control-plane row is empty across those columns.

kind's kube-proxy and kindnet DaemonSets tolerate every taint, so a copy of
each is scheduled onto the fake nodes. KWOK's pod stage then marks those
copies Running. They are not processes. The real kube-proxy and kindnet pods
are the ones on `<cluster>-control-plane`.

### 4. Schedule one pod on GB300

`scripts/apply-nodes.sh` leaves kubectl on `kind-onprem-gpu-labs`, while
`scripts/install-jobset.sh` and `scripts/install-lws.sh` default to
`nebius-gpu-labs`. Pass `--context kind-<cluster>` on `kubectl` commands so
you know which cluster they target. Sections 4 through 11 use
`kind-nebius-gpu-labs`; substitute `kind-coreweave-gpu-labs` or
`kind-onprem-gpu-labs` (and pass that cluster name to the install scripts) to
run them on another cluster.

```bash
kubectl --context kind-nebius-gpu-labs apply -f manifests/pods/gb300-pause.yaml
kubectl --context kind-nebius-gpu-labs get pod gb300-pause -o wide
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

### 5. Claim one GB300 device with DRA

Kubernetes 1.37 on this kind node already serves `resource.k8s.io/v1`.
`kind/cluster.yaml` stays as it is. The objects below are static. There is
no DRA driver process. `scripts/apply-nodes.sh` already applied
`deviceclasses.yaml` and `resourceslices.yaml` on all three clusters;
re-applying them here is a no-op.

```bash
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/deviceclasses.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/resourceslices.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/gb300-claim.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/gb300-pod.yaml
```

`manifests/dra/gb300-pod.yaml` is one pause pod, `gb300-dra`. It tolerates
`kwok.x-k8s.io/node=fake:NoSchedule` and references ResourceClaim
`gb300-gpu`. It does not request `nvidia.com/gpu` and it does not set a
nodeSelector. The container is `registry.k8s.io/pause:3.10`. KWOK marks the
pod Running. There is still no GPU.

The claim asks DeviceClass `nvidia-gb300` for one device. The scheduler
allocates device `gpu-0` from pool `nvidia-gb300` and sets the claim's node
selector to that node. `kubectl --context kind-nebius-gpu-labs get pod -o wide`
shows NODE `nvidia-gb300`.

DeviceClass, ResourceSlice, and ResourceClaim replace the extended resource:

- An extended resource is a count on the node. Both NVIDIA nodes advertise
  `nvidia.com/gpu`, so a request of 1 fits either one. The product label is
  a second field the pod has to set itself.
- A DeviceClass is that category without a count. `nvidia-gb300` and
  `nvidia-b300` share driver `gpu.nvidia.kuncoro.io`. The CEL selector
  reads attribute `product`. GB300 and B300 are different attributes, not
  different resource names. `amd-gpu` selects driver `gpu.amd.kuncoro.io`
  and `google-tpu` selects driver `tpu.google.kuncoro.io`, the same split
  that `amd.com/gpu` and `google.com/tpu` were doing as extended resources.
- A ResourceSlice is the inventory. Each base KWOK node publishes 8 devices on
  one static slice, tied to that node with `nodeName`. The scheduler reads
  the slices. No driver is installed to prepare a device.
- A ResourceClaim is the request. `gb300-gpu` asks for one device from
  class `nvidia-gb300`. The scheduler picks the device and the node. The
  pod follows the claim.

This is the only pod this slice adds. It is not gang scheduling and it does
not install a queue.

### 6. Gang-schedule a GB300 JobSet

`kind/cluster.yaml` turns on `GenericWorkload`,
`TopologyAwareWorkloadScheduling`, and `DRAWorkloadResourceClaims`, and it
serves `scheduling.k8s.io/v1beta1`. JobSet's gang policy creates a
`PodGroup` in that API. `scripts/create-cluster.sh` passes `--name` and
uses this file for every new cluster. Recreate a cluster that was created
before these feature gates.

`scripts/install-jobset.sh` defaults to `nebius-gpu-labs` (pass a cluster
name to target another cluster).

```bash
scripts/install-jobset.sh
kubectl --context kind-nebius-gpu-labs apply -f manifests/jobset/gb300-device.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/jobset/gb300-pair.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/jobset/gb300-too-big.yaml
```

`scripts/install-jobset.sh` installs JobSet v0.13.1, turns on the controller
gate `JobSetWorkloadAwareSchedulingAPI`, and deletes the KWOK stage
`pod-complete`. That stage is in upstream `stage-fast.yaml`. It marks every
pod owned by a Job `Succeeded` as soon as the pod is `Running`, so a JobSet
would finish before you can see the gang. Running `scripts/install-kwok.sh`
again puts the stage back.

`gb300-device` is a ResourceClaimTemplate for one device from DeviceClass
`nvidia-gb300` (driver `gpu.nvidia.kuncoro.io`, attribute `product=GB300`).
`gb300-pair` is a JobSet of 2 pause pods. Each pod tolerates
`kwok.x-k8s.io/node=fake:NoSchedule` and takes one claim from that template.
`spec.scheduling.schedulingPolicy.gang` tells JobSet to make one PodGroup
whose `minCount` is 2. The scheduler admits both pods or neither. They land
on `nvidia-gb300` and stay `Running`.

`gb300-too-big` is the same shape with 7 pods. The GB300 slice has 8
devices. `gb300-dra` holds one and `gb300-pair` holds two, so 5 are left.
Seven is more than that. The PodGroup `minCount` is 7, and the scheduler
reports that the minimum cannot be satisfied. All 7 pods stay `Pending`.
None of them is `Running` while `gb300-pair` is.

The gang is the JobSet scheduling policy plus the in-tree workload-aware
scheduler. It is not Kueue, and it is not a queue. Pod failure policy does
not do this: a pod that cannot fit stays `Pending`, it does not fail.

```bash
kubectl --context kind-nebius-gpu-labs get jobset,podgroup
kubectl --context kind-nebius-gpu-labs get pods -o wide
```

### 7. Two Kueue queues with GB300 quota

`scripts/install-kueue.sh` with no argument installs Kueue on all three
clusters and leaves kubectl on `kind-onprem-gpu-labs`; pass `nebius-gpu-labs`
to install only on `nebius-gpu-labs`. Either way, pass
`--context kind-nebius-gpu-labs` on the `kubectl` commands below.

```bash
scripts/install-kueue.sh nebius-gpu-labs
kubectl --context kind-nebius-gpu-labs apply -f manifests/kueue/queues.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/kueue/gb300-high.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/kueue/gb300-high-extra.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/kueue/gb300-low.yaml
```

`scripts/install-kueue.sh` installs Kueue v0.21.0 and maps DeviceClass
`nvidia-gb300` to the quota name `gpu.kuncoro.io/gb300`. A JobSet that
references `gb300-device` consumes one unit of that quota per pod.

`queues.yaml` is two queues, not one shared pool:

- LocalQueue `high` points at ClusterQueue `gb300-high`. Workload priority
  class `high` is 1000.
- LocalQueue `low` points at ClusterQueue `gb300-low`. Workload priority
  class `low` is 100.
- Both ClusterQueues offer flavor `gb300` with `nominalQuota: 2` for
  `gpu.kuncoro.io/gb300`. They are not in a cohort, so neither can borrow
  the other's unused quota.

A JobSet of 2 pods uses the whole quota of its queue. `gb300-high` is
admitted and its pods run on `nvidia-gb300`. `gb300-high-extra` is the
second JobSet in `high`. Kueue sets `spec.suspend: true` on it and does
not create pods. Its Workload stays `Admitted=False` with
`QuotaReserved=False`, reason `WaitingForQuota`:
`insufficient unused quota for gpu.kuncoro.io/gb300 in flavor gb300, 2 more needed`.
That is Kueue, not the scheduler leaving pods `Pending`. It stays
suspended while `gb300-low` still has its 2 unused. `gb300-low` is the
lower-priority JobSet. It is admitted by `gb300-low` on that queue's own
quota, and `gb300-high-extra` is still not admitted.

`gb300-pair` and `gb300-too-big` have no queue label. Kueue does not
suspend them.

```bash
kubectl --context kind-nebius-gpu-labs get clusterqueue,localqueue,workloadpriorityclass
kubectl --context kind-nebius-gpu-labs get clusterqueue gb300-high gb300-low -o custom-columns='NAME:.metadata.name,PENDING:.status.pendingWorkloads,ADMITTED:.status.admittedWorkloads,USED:.status.flavorsUsage[0].resources[0].total,BORROWED:.status.flavorsUsage[0].resources[0].borrowed'
kubectl --context kind-nebius-gpu-labs get workloads.kueue.x-k8s.io
kubectl --context kind-nebius-gpu-labs get jobset
```

### 8. Place a JobSet in one NVLink domain

The control plane already has `TopologyAwareWorkloadScheduling`. JobSet
copies `spec.scheduling.schedulingConstraints.topology` onto the PodGroup.
The key is a node label. Every pod in the gang must sit in one value of
that label. The scheduler uses that PodGroup field. Device attributes on
the ResourceSlice are the same rack and domain, written so you can see
them, and they are not what this constraint reads. `scripts/apply-nodes.sh`
already applied `manifests/topology/nodes.yaml` and `slices.yaml`; re-applying
them here is safe.

```bash
kubectl --context kind-nebius-gpu-labs apply -f manifests/topology/nodes.yaml
kubectl --context kind-nebius-gpu-labs apply --server-side --subresource=status -f manifests/topology/nodes.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/topology/slices.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/topology/nvlink-pair.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/topology/nvlink-too-wide.yaml
```

Four KWOK nodes, driver `gpu.nvidia.kuncoro.io`. The two `a1` nodes
publish two GB300 devices. The other two publish one.
The original GB300, B300, AMD, and TPU nodes stay as they are.

| Node | Rack | NVLink domain |
| --- | --- | --- |
| `gpu-rack-a-a1-0`, `gpu-rack-a-a1-1` | `rack-a` | `a1` |
| `gpu-rack-a-a2-0` | `rack-a` | `a2` |
| `gpu-rack-b-b1-0` | `rack-b` | `b1` |

`nvlink-pair` is two pause pods. They tolerate
`kwok.x-k8s.io/node=fake:NoSchedule`, claim one GB300 device each, and
must share `topology.kuncoro.io/nvlink`. Only domain `a1` has two nodes,
so the pods run on `gpu-rack-a-a1-0` and `gpu-rack-a-a1-1`.

`nvlink-too-wide` is the same shape with three pods. No domain has three
nodes. The scheduler reports `0/2 nodes are available: 2 cannot allocate
all claims` and all three pods stay `Pending`. These JobSets have no
Kueue queue label.

```bash
kubectl --context kind-nebius-gpu-labs get nodes -l topology.kuncoro.io/fabric=nvlink -o custom-columns='NAME:.metadata.name,RACK:.metadata.labels.topology\.kuncoro\.io/rack,NVLINK:.metadata.labels.topology\.kuncoro\.io/nvlink'
kubectl --context kind-nebius-gpu-labs get podgroups.scheduling.k8s.io -l jobset.sigs.k8s.io/jobset-name=nvlink-pair -o custom-columns='NAME:.metadata.name,KEY:.spec.schedulingConstraints.topology[0].key,MIN:.spec.schedulingPolicy.gang.minCount'
kubectl --context kind-nebius-gpu-labs get pods -l 'jobset.sigs.k8s.io/jobset-name in (nvlink-pair,nvlink-too-wide)' -o wide
```

### 9. Simulated inference server

LeaderWorkerSet v1.0.0 can set the same PodGroup topology field JobSet
uses. `scripts/install-lws.sh` defaults to `nebius-gpu-labs` (pass a cluster
name to target another cluster), installs LWS, and turns on
`WorkloadAwareScheduling` with the native Kubernetes scheduler.
`gb300-infer` is one leader and one worker. Each claims one device from
DeviceClass `nvidia-gb300`. The PodGroup key is
`topology.kuncoro.io/nvlink` and `minCount` is 2, so both pods share one
NVLink domain. Pod anti-affinity on `kubernetes.io/hostname` puts them on
different nodes. The only domain with two nodes is `a1`, so the leader
runs on `gpu-rack-a-a1-0` and the worker on `gpu-rack-a-a1-1`. There is
no Kueue queue label.

```bash
scripts/install-lws.sh
kubectl --context kind-nebius-gpu-labs apply -f manifests/lws/gb300-infer.yaml
```

The leader container command is a small Python HTTP server. `GET /health`
returns `{"status":"ok"}`. `POST /v1/chat/completions` returns a fixed
chat completion whose content is `hello from gb300`. It does not load a
model. Service `gb300-infer-leader` selects that leader. The a1 nodes are
KWOK, so a kubelet does not start the process. A curl to the Service
times out until something listens on the leader pod IP. The Service
itself is wired to that address: when the same stub listens there, the
curl returns the completion.

```bash
kubectl --context kind-nebius-gpu-labs get pods -l app=gb300-infer -o wide
kubectl --context kind-nebius-gpu-labs get podgroups.scheduling.k8s.io -l leaderworkerset.sigs.k8s.io/name=gb300-infer -o custom-columns='NAME:.metadata.name,KEY:.spec.schedulingConstraints.topology[0].key,MIN:.spec.schedulingPolicy.gang.minCount'
```

### 10. One pause pod on the TPU

DeviceClass `google-tpu` selects driver `tpu.google.kuncoro.io`. The only
slice for that driver is on node `google-tpu`. The pod does not request
`nvidia.com/gpu`.

```bash
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/tpu-claim.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/dra/tpu-pod.yaml
kubectl --context kind-nebius-gpu-labs get pod tpu-pause -o wide
kubectl --context kind-nebius-gpu-labs get resourceclaim tpu-device -o jsonpath='pool={.status.allocation.devices.results[0].pool} device={.status.allocation.devices.results[0].device} driver={.status.allocation.devices.results[0].driver}{"\n"}'
```

`tpu-pause` is one pause container. It tolerates
`kwok.x-k8s.io/node=fake:NoSchedule` and claims one device from
`tpu-device`. The scheduler places it on `google-tpu`.

### 11. NVLink failure

These objects are what node-problem-detector would write for an NVLink
failure. NPD is not installed. The nodes are KWOK, so they do not run that
process.

`gpu-rack-c-c1-0` is a rack-c / domain `c1` node. Its condition
`NVLinkError` is `True`, and it has taint
`nvlink.kuncoro.io/error=true:NoSchedule` plus the KWOK taint.
`nvlink-error-pause` selects that node and tolerates only the KWOK taint,
so it stays `Pending`. Nobody files a claim for a broken device.

The healthy `a1`, `a2`, and `b1` nodes are unchanged. `scripts/apply-nodes.sh`
already applied `manifests/failures/nodes.yaml` and `slices.yaml`; re-applying
them here is safe.

```bash
kubectl --context kind-nebius-gpu-labs apply -f manifests/failures/nodes.yaml
kubectl --context kind-nebius-gpu-labs apply --server-side --subresource=status -f manifests/failures/nodes.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/failures/slices.yaml
kubectl --context kind-nebius-gpu-labs apply -f manifests/failures/nvlink-pod.yaml
kubectl --context kind-nebius-gpu-labs describe pod nvlink-error-pause
```

### 12. Training and inference queues

`scripts/install-kueue.sh` installs Kueue v0.21.0 on each kind cluster,
deletes the KWOK `pod-complete` stage so the sample Jobs stay Running, and
applies ClusterQueue `training` and ClusterQueue `inference`. Each has a
LocalQueue of the same name in `default`, flavor `gb300`, and
`nominalQuota: "2"` for `gpu.kuncoro.io/gb300`. DeviceClass `nvidia-gb300`
is the quota unit, one per claimed device.

Both ClusterQueues set `spec.cohortName: gb300-pool`, so either one can use
quota the other is not using. WorkloadPriorityClass `inference` is `1000`
and `training` is `100`. Every sample Job sets
`kueue.x-k8s.io/priority-class` to the class of its queue.

Preemption is not symmetric. `inference` sets `reclaimWithinCohort`,
`withinClusterQueue`, and `borrowWithinCohort.policy` to `LowerPriority`.
`training` sets all three to `Never`. Training can still borrow idle
inference quota. It cannot preempt an inference workload to take that
quota back. Inference can borrow idle training quota, and it can reclaim
quota that a lower-priority training workload borrowed.

The sample Jobs are batch/v1 pause pods with a ResourceClaimTemplate. The
script deletes Jobs that already carry `kueue.x-k8s.io/queue-name` before
it applies the samples, so a second run picks up the priority class.
After that, the three clusters do not show the same counts:

- `nebius-gpu-labs`: training total `3`, borrowed `1`, admitted 3, pending 0.
  `nebius-train-wait` borrowed the idle inference quota. Inference total
  `1`, borrowed `0`, admitted 1, pending 0. `gpu-rack-a-a1-0` is full and
  `gpu-rack-a-a1-1` is partial.
- `coreweave-gpu-labs`: inference total `3`, borrowed `1`, admitted 3,
  pending 0. `coreweave-infer-wait` is Running on borrowed training quota,
  and `coreweave-train-a` stays Running (total `1`, borrowed `0`).
  `gpu-rack-a-a2-0` and `gpu-rack-a-a1-0` are full.
- `onprem-gpu-labs`: training total `3`, borrowed `1`, admitted 3, pending 1.
  `onprem-train-wait-b` stays suspended. Inference total `1`, borrowed `0`,
  admitted 1, pending 0. `nvidia-gb300` is partial and `gpu-rack-b-b1-0`
  is full.

`scripts/install-kueue.sh` with no argument loops over all three clusters and
leaves kubectl on `kind-onprem-gpu-labs`. Pass `--context kind-<cluster>` to
inspect a specific cluster (`kind-nebius-gpu-labs`,
`kind-coreweave-gpu-labs`, or `kind-onprem-gpu-labs`):

```bash
scripts/install-kueue.sh
kubectl --context kind-coreweave-gpu-labs get clusterqueue training inference \
  -o custom-columns='NAME:.metadata.name,PENDING:.status.pendingWorkloads,ADMITTED:.status.admittedWorkloads,USED:.status.flavorsUsage[0].resources[0].total,BORROWED:.status.flavorsUsage[0].resources[0].borrowed'
kubectl --context kind-coreweave-gpu-labs get workloads.kueue.x-k8s.io
kubectl --context kind-onprem-gpu-labs get jobs,pods -o wide
```

Borrowing shows up as `BORROWED` greater than `0` while the lender's Job
is still Running. Reclamation is the other direction. A new inference Job
submitted while training is borrowing inference's nominal quota is admitted,
and the borrowing training Workload gets `Preempted=True` with reason
`InCohortReclamation`. The message names the preemptor path
`/gb300-pool/inference` and the preemptee path `/gb300-pool/training`.
`onprem-train-wait-b` does not get that condition: training's policy is
`Never`, so it keeps waiting.

### 13. Dashboard

```bash
python3 dashboard/server.py
```

Open `http://127.0.0.1:8765`. The server uses the Python standard library and
shells out to `kubectl` to read all three clusters (`kind-nebius-gpu-labs`,
`kind-coreweave-gpu-labs`, and `kind-onprem-gpu-labs`).

![GPU lab floor dashboard](dashboard/screenshot.png)

Each cluster is rendered as a floor plan with a summary bar at the top (free
devices, allocated devices, capacity, failed count, banned count, and whether
Kueue queues are installed):

- **Rack and NVLink floor-plan heatmap:** racks (`topology.kuncoro.io/rack`)
  sit in a row with gaps between them. Inside each rack,
  `topology.kuncoro.io/nvlink` domains group the node bays. Each bay shows one
  tile per device from that node's ResourceSlice and an allocation fill bar.
- **Base accelerators bay:** nodes without a `topology.kuncoro.io/rack` label
  (`nvidia-gb300`, `nvidia-b300`, `amd-gpu`, `google-tpu`) sit in a separate
  bay below the racks.
- **Allocated devices, not hardware utilization:** a device counts as
  allocated when a ResourceClaim holding it is reserved for a `Running` pod.
  Capacity comes from ResourceSlices. The colors and counts reflect allocated
  devices, not GPU hardware utilization.

Node state colors:

- **Idle (pale green):** healthy, 0% allocated.
- **Partial (yellow to orange heat):** three allocation tiers — up to 33%, up
  to 67%, and under 100% allocated.
- **Fully allocated (dark red):** 100% of the node's devices are allocated.
- **Banned (purple stripes):** an extra `NoSchedule` taint beyond
  `kwok.x-k8s.io/node` (such as `nvlink.kuncoro.io/error=true:NoSchedule`), or
  the node is marked `unschedulable`.
- **Failed (crimson):** `NVLinkError=True` or `Ready` is not `True`.
- **Failed and banned (crimson and purple stripes, both badges):** both
  conditions apply (`gpu-rack-c-c1-0` is in this state).

Hover a node bay for a quick tooltip (node name, rack, NVLink domain, product,
state, and allocated/capacity count). Click a bay to pin it in the right-hand
**Inspector** panel, which lists cluster, rack, NVLink domain, driver,
product, state, allocated and free devices, `Ready` / `NVLinkError` /
`Unschedulable`, full conditions, all taints, and `NoSchedule` ban taints.

Below each floor plan, the **Queues** section displays per-cluster `training`
and `inference` ClusterQueue cards (quota, used, admitted, waiting, and a
usage bar, plus any other ClusterQueues beside them and a LocalQueues table
below). Used comes from `flavorsUsage` and can be higher than `nominalQuota`
when that queue has borrowed from `gb300-pool`. The screenshot above is that
borrowed state: CoreWeave inference shows 3 used of 2, and on-prem training
still has one Job waiting. When Kueue is not installed on a cluster, the
cards show "Not installed" and leave the counts blank (`—`) rather than
showing zeros.

### Tear down

```bash
scripts/teardown.sh
```

With no argument this deletes all three kind clusters (`nebius-gpu-labs`,
`coreweave-gpu-labs`, and `onprem-gpu-labs`). Pass one cluster name to delete
only that cluster: `scripts/teardown.sh nebius-gpu-labs`. Each cluster's fake
nodes live in its API server, so they are deleted with it.
