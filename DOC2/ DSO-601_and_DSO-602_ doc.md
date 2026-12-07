-# Sprint 6 Documentation: DSO-601 and DSO-602

## DSO-601 — Deploy Backend and Frontend Workloads

### Objective

Deploy the PostureSec backend and frontend applications using Kubernetes Deployments, configure health probes, and ensure the workloads maintain the required number of replicas.

### Implementation

The backend and frontend were deployed as separate Kubernetes Deployments.

**Backend Deployment**
- Deployment manages two backend replicas.
- Container image is hosted on GitHub Container Registry (GHCR).
- Application listens on port `5000`.
- Readiness and liveness probes use the `/api/health` endpoint.
- An initialization container checks database connectivity before the backend starts.
- The Deployment uses the `ghcr-secret` image pull secret.

**Frontend Deployment**
- Deployment manages two frontend replicas.
- Container image is hosted on GHCR.
- Application listens on port `8080`.
- Readiness and liveness probes use the `/` endpoint.
- The frontend is configured to run with restricted container privileges.

### Health Checks and Workload Verification

The Kubernetes health probes help ensure that containers are healthy and ready to receive traffic.

- Readiness probes determine when a container can receive traffic.
- Liveness probes help Kubernetes identify containers that need to be restarted.
- Deployment controllers maintain the desired number of replicas.

During the deployment verification, both backend and frontend workloads reached **2/2 Ready**.

The backend health endpoint returned HTTP 200, and the frontend homepage loaded successfully.

### Issue Encountered: GHCR Image Pull Authentication

During deployment, the application pods encountered:

- `ErrImagePull`
- `ImagePullBackOff`
- HTTP 403 Forbidden from GitHub Container Registry.

The issue was caused by image-pull authentication.

**Resolution:**

1. Created or updated the Kubernetes image pull secret named `ghcr-secret` using a valid GitHub token.
2. Ensured the Deployments referenced the image pull secret.
3. Restarted the affected Deployments.
4. Verified that the application pods recovered.

### Evidence and Validation

The available deployment records confirm:

- Backend and frontend Deployments were configured with two replicas each.
- Both workloads reached 2/2 Ready during deployment verification.
- The backend health endpoint returned HTTP 200.
- The frontend homepage loaded successfully.
- The GHCR authentication issue was resolved.

### Evidence screenshots
![alt text](image-3.png)

### Key Takeaways

- Kubernetes Deployments provide declarative workload management and replica control.
- Readiness and liveness probes improve application reliability.
- Private container registries require correctly configured image-pull credentials.
- Deployment configuration should be validated alongside actual pod health.

---

## DSO-602 — Deploy PostgreSQL Using StatefulSet and Persistent Storage

### Objective

Deploy PostgreSQL using a Kubernetes StatefulSet and configure persistent storage so that database data survives pod recreation.

### Implementation

PostgreSQL was deployed using a StatefulSet named:

`posturesec-db`

The database workload was configured with:

- One PostgreSQL replica.
- PostgreSQL 16 Alpine container image.
- A headless Kubernetes Service.
- A PersistentVolumeClaim created through `volumeClaimTemplates`.
- A `10Gi` storage request.
- `ReadWriteOnce` access mode.
- A dedicated StorageClass named `posturesec-ebs-sc`.

### StorageClass Configuration

The StorageClass was configured with the following properties:

| Property | Configuration |
|---|---|
| Name | `posturesec-ebs-sc` |
| Provisioner | `ebs.csi.eks.amazonaws.com` |
| Volume type | `gp3` |
| Encryption | Enabled |
| Reclaim policy | `Retain` |
| Volume binding mode | `WaitForFirstConsumer` |
| Volume expansion | Enabled |

The configuration uses Amazon EBS CSI provisioning for persistent storage.

### StatefulSet Configuration

The PostgreSQL StatefulSet was configured to:

- Maintain one database replica.
- Use the PostgreSQL 16 Alpine image.
- Retrieve database credentials from the `posturesec-db-secret` Kubernetes Secret.
- Mount persistent storage at `/var/lib/postgresql/data`.
- Use the `pg_isready` command for readiness and liveness checks.
- Use a PersistentVolumeClaim template to request storage.

The database Service was configured as a headless Service to support stable network identity for the StatefulSet.

### Persistence Verification

The purpose of this task was to confirm that database data would survive pod recreation.

The recorded verification process involved:

1. Writing a test record into PostgreSQL.
2. Confirming that the record was available.
3. Recreating the database pod.
4. Checking the database again.
5. Confirming that the previously inserted record remained available.

The test record used was:

`Sprint 6 persistence verification`

The record was successfully retrieved after pod recreation, demonstrating that the database was using persistent storage rather than relying only on the container's temporary filesystem.

The PersistentVolumeClaim was also recorded as `Bound`.

### Evidence and Validation

The available records support the following:

- PostgreSQL StatefulSet configuration was implemented.
- Persistent storage was configured through a PVC template.
- The PVC reached the `Bound` state.
- Database persistence was verified after pod recreation.
- The StorageClass was configured for encrypted gp3 EBS volumes.

**Evidence screenshots:** 
![alt text](image.png)
![alt text](image-1.png)
![alt text](image-2.png)

### Key Takeaways

- StatefulSets are suitable for stateful workloads that require stable identities.
- PersistentVolumeClaims provide storage independent of an individual pod lifecycle.
- StorageClasses define how persistent volumes are provisioned.
- Database persistence must be verified by testing data survival after pod recreation.
- Encryption at rest is an important storage security control.

---
