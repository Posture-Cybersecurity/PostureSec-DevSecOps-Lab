# Sprint 6 Documentation: DSO-603 and DSO-604

**Project:** PostureSec DevSecOps Lab  
**Namespace:** `posturesec`  
**Kubernetes manifest:** `k8s/posturesec.yaml`  
**Original deployment environment:** Amazon EKS (`posturesec-eks`, `us-east-1`)

---

# DSO-603 — Kubernetes Secrets, ConfigMaps and Manifest Management

## 1. Objective

Manage application configuration and sensitive information using Kubernetes ConfigMaps and Secrets.

The objective was to separate non-sensitive application configuration from credentials, reference these resources securely from application workloads, and manage the Kubernetes resources through a consolidated manifest.

## 2. ConfigMap implementation

A ConfigMap named `posturesec-config` was used to provide non-sensitive application configuration.

| Configuration key | Value |
|---|---|
| `DB_HOST` | `posturesec-db` |
| `DB_PORT` | `5432` |
| `PORT` | `5000` |

The backend Deployment references the ConfigMap using:

```yaml
envFrom:
  - configMapRef:
      name: posturesec-config
```

This allows the backend container to receive configuration as environment variables without hardcoding these values into the application image.

### Screenshot evidence — ConfigMap

**Screenshot 1: ConfigMap configuration**

Capture or insert evidence showing the ConfigMap resource and its configuration keys.

![alt text](image.png)

*Evidence: `kubectl get configmap posturesec-config -n posturesec -o yaml`*

## 3. Kubernetes Secrets implementation

Sensitive database credentials were managed using a Kubernetes Secret named:

`posturesec-db-secret`

The database credentials include:

- `POSTGRES_USER`
- `POSTGRES_PASSWORD`
- `POSTGRES_DB`

The PostgreSQL StatefulSet consumes the Secret using:

```yaml
envFrom:
  - secretRef:
      name: posturesec-db-secret
```

The backend Deployment references individual Secret keys:

```yaml
env:
  - name: DB_USER
    valueFrom:
      secretKeyRef:
        name: posturesec-db-secret
        key: POSTGRES_USER

  - name: DB_PASSWORD
    valueFrom:
      secretKeyRef:
        name: posturesec-db-secret
        key: POSTGRES_PASSWORD

  - name: DB_NAME
    valueFrom:
      secretKeyRef:
        name: posturesec-db-secret
        key: POSTGRES_DB
```

### Screenshot evidence — Database Secret

**Screenshot 2: PostgreSQL Secret configuration**

![alt text](image-1.png)

*Evidence: `kubectl describe secret posturesec-db-secret -n posturesec`*


## 4. GitHub Container Registry authentication

A second Secret named `ghcr-secret` was configured for authenticating with GitHub Container Registry.

The backend and frontend Deployments reference it through:

```yaml
imagePullSecrets:
  - name: ghcr-secret
```

This allows Kubernetes to authenticate when pulling private application images from GHCR.

### Screenshot evidence — GHCR image-pull Secret

**Screenshot 3: GHCR authentication Secret**

![alt text](image-2.png)

*Evidence: `kubectl describe secret ghcr-secret -n posturesec`*


## 5. Consolidated Kubernetes manifest

The PostureSec application resources were maintained in:

`k8s/posturesec.yaml`

The consolidated manifest contains application configuration, workload definitions, storage resources, Services and NetworkPolicies.

The historical deployment workflow included:

```bash
kubectl apply --dry-run=server -f k8s/posturesec.yaml

kubectl apply -f k8s/posturesec.yaml
```

The historical deployment documentation records successful server-side validation and creation of the 12 resources in the manifest.

### Screenshot evidence — Manifest validation and application

**Screenshot 5: Kubernetes manifest application**

![alt text](image-3.png)

## 6. Validation and evidence summary

The available deployment records support:

- Backend reference to `posturesec-config`.
- PostgreSQL reference to `posturesec-db-secret`.
- Backend reference to individual database Secret keys.
- Backend and frontend references to `ghcr-secret`.
- Successful historical server-side manifest validation.
- creation of the 12 resources in the consolidated manifest.


## 7. Outcome

The PostureSec application configuration and credentials were separated using Kubernetes ConfigMaps and Secrets.

The workloads were configured to consume the appropriate resources, while the Kubernetes application resources were maintained in a consolidated manifest.

---

# DSO-604 — Kubernetes Service Types and NetworkPolicies

## 1. Objective

Configure Kubernetes Services to provide appropriate network access to PostureSec application components and use NetworkPolicies to restrict unnecessary communication between workloads.

The intended application communication flow was:

**Frontend → Backend → PostgreSQL**

The database should remain internal, while the frontend serves as the application entry point.

## 2. Kubernetes Services implementation

Three Services were defined in the `posturesec` namespace.

### A. PostgreSQL headless Service

**Service name:** `posturesec-db`  
**Service type:** Headless Service (`clusterIP: None`)

```yaml
apiVersion: v1
kind: Service
metadata:
  name: posturesec-db
  namespace: posturesec
spec:
  clusterIP: None
  selector:
    app.kubernetes.io/name: posturesec-db
  ports:
    - port: 5432
      targetPort: 5432
      protocol: TCP
```

The headless Service provides stable network identity for the PostgreSQL StatefulSet.

### B. Backend Service

**Service name:** `posturesec-backend`  
**Service type:** ClusterIP

```yaml
apiVersion: v1
kind: Service
metadata:
  name: posturesec-backend
  namespace: posturesec
spec:
  type: ClusterIP
  selector:
    app.kubernetes.io/name: posturesec-backend
  ports:
    - port: 5000
      targetPort: 5000
      protocol: TCP
```

The backend Service provides internal access to the PostureSec API on port `5000`.

### C. Frontend Service

**Service name:** `posturesec-frontend`  
**Service type:** NodePort

```yaml
apiVersion: v1
kind: Service
metadata:
  name: posturesec-frontend
  namespace: posturesec
spec:
  type: NodePort
  selector:
    app.kubernetes.io/name: posturesec-frontend
  ports:
    - port: 80
      targetPort: 8080
      protocol: TCP
```

The frontend was configured as NodePort rather than LoadBalancer because the AWS account could not create Elastic Load Balancers.

Port-forwarding was used during application validation:

```bash
kubectl port-forward svc/posturesec-frontend \
  8080:80 -n posturesec
```

The frontend could then be accessed locally at:

`http://localhost:8080`

### Screenshot evidence — Kubernetes Services

**Screenshot 6: Service types and configuration**

![alt text](image-5.png)

*Evidence: `kubectl get svc -n posturesec`*

**Screenshot 7: Service details**

![alt text](image-6.png)
![alt text](image-7.png)
![alt text](image-8.png)

*Evidence: `kubectl describe svc posturesec-frontend -n posturesec`*

## 3. Service architecture summary

| Component | Service type | Port | Purpose |
|---|---|---:|---|
| PostgreSQL | Headless | 5432 | Stable database identity |
| Backend | ClusterIP | 5000 | Internal API access |
| Frontend | NodePort | 80 | Application entry point |

## 4. NetworkPolicies implementation

Four NetworkPolicies were included in `k8s/posturesec.yaml`.

Their purpose was to establish default-deny ingress and explicitly permit the intended application communication paths.

### A. Default-deny ingress

**Policy name:** `default-deny-ingress`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: posturesec
spec:
  podSelector: {}
  policyTypes:
    - Ingress
```

This policy selects all pods in the namespace and establishes default-deny ingress behavior for those pods.

### B. Database ingress restriction

**Policy name:** `posturesec-db-allow-backend-only`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: posturesec-db-allow-backend-only
  namespace: posturesec
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: posturesec-db
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: posturesec-backend
      ports:
        - port: 5432
          protocol: TCP
```

This policy selects PostgreSQL pods and permits ingress on port `5432` from pods carrying the backend label.

### C. Backend ingress restriction

**Policy name:** `posturesec-backend-allow-frontend-only`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: posturesec-backend-allow-frontend-only
  namespace: posturesec
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: posturesec-backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app.kubernetes.io/name: posturesec-frontend
      ports:
        - port: 5000
          protocol: TCP
```

This policy selects backend pods and permits ingress on port `5000` from frontend pods.

### D. Frontend ingress policy

**Policy name:** `posturesec-frontend-allow-ingress`

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: posturesec-frontend-allow-ingress
  namespace: posturesec
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: posturesec-frontend
  policyTypes:
    - Ingress
  ingress:
    - ports:
        - port: 8080
          protocol: TCP
```

This policy selects frontend pods and allows ingress on port `8080`.

## 5. NetworkPolicy evidence

**Screenshot 8: NetworkPolicy resources**

![alt text](image-10.png)

*Evidence: `kubectl get networkpolicies -n posturesec`*

**Screenshot 9: Default-deny ingress policy details**

![alt text](image-11.png)

*Evidence: `kubectl describe networkpolicy default-deny-ingress -n posturesec`*

**Screenshot 10: Database NetworkPolicy details**

![alt text](image-12.png)

*Evidence: `kubectl describe networkpolicy posturesec-db-allow-backend-only -n posturesec`*

**Screenshot 11: Backend NetworkPolicy details**

![alt text](image-13.png)

*Evidence: `kubectl describe networkpolicy posturesec-backend-allow-frontend-only -n posturesec`*

**Screenshot 12: Frontend NetworkPolicy details**

![alt text](image-14.png)

*Evidence: `kubectl describe networkpolicy posturesec-frontend-allow-ingress -n posturesec`*

## 6. Intended application traffic flow

```text
              Application Users
                      |
                      v
              FRONTEND (8080)
                      |
                      v
              BACKEND (5000)
                      |
                      v
             POSTGRESQL (5432)
```

| Source | Destination | Port | Intended access |
|---|---|---:|---|
| Frontend | Backend | 5000 | Allowed |
| Backend | PostgreSQL | 5432 | Allowed |
| Other pods | PostgreSQL | 5432 | Denied by intended policy |
| Other pods | Backend | 5000 | Denied by intended policy |

The NetworkPolicies define ingress rules. They do not independently establish egress restrictions.


## 7. Operational considerations

1. Use ClusterIP for services that should remain internal.
2. Use a headless Service where stable StatefulSet network identity is required.
3. Use NodePort when a LoadBalancer cannot be provisioned, while understanding its exposure and operational trade-offs.
4. Use NetworkPolicies to define intended communication boundaries.
5. Confirm that the cluster networking implementation supports NetworkPolicy enforcement.
6. Test both permitted and denied traffic paths before declaring network isolation fully verified.

## 9. Outcome

The PostureSec application was configured with three distinct Service types:

- Headless Service for PostgreSQL.
- ClusterIP for the backend.
- NodePort for the frontend.

Four NetworkPolicies were included to define default-deny ingress and the intended frontend-to-backend-to-database communication boundaries.

---

# Overall Sprint 6 Summary

DSO-603 focused on separating application configuration and sensitive credentials through Kubernetes ConfigMaps and Secrets, while maintaining the application resources in a consolidated manifest.

DSO-604 focused on Kubernetes Service exposure and network segmentation through Service types and NetworkPolicies.

Together, these tasks contributed to a more structured and security-conscious Kubernetes application architecture.
