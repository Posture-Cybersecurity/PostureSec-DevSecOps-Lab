# DSO-W6: Kubernetes CrashLoopBackOff Incident Report

## 1. Incident Information

| Item | Details |
|---|---|
| Project | PostureSec DevSecOps Lab |
| Incident | INC-006 – CrashLoopBackOff |
| Sprint | Sprint 6 |
| Task | DSO-W6 |
| Environment | AWS Elastic Kubernetes Service (EKS) |
| Cluster | posturesec-eks |
| Namespace | posturesec |
| Affected component | PostureSec Backend |
| Database | PostgreSQL |
| Incident status | Resolved |

## 2. Incident Overview

During the Kubernetes War Room exercise, the PostureSec backend application experienced repeated startup failures, causing its Kubernetes pods to enter the `CrashLoopBackOff` state.

Although the frontend remained accessible and PostgreSQL was running, users could not complete account registration because the backend was unavailable.

The objective of this investigation was to identify the underlying cause, restore backend functionality, verify application health and document the remediation.

## 3. Initial Symptoms and Impact

Initial investigation revealed the following:

- Both backend replicas were in `CrashLoopBackOff`.
- Backend containers experienced repeated restarts.
- Readiness probes failed because the backend application was not listening on port 5000.
- The frontend pods remained Running and Ready.
- PostgreSQL remained Running and accepted database connections.
- The backend Service had no healthy endpoints.
- The frontend loaded in the browser, but account registration failed.

### Screenshot 1: Initial CrashLoopBackOff

**Filename:** `DSO-W6-12-crashloop-pods.png`

![alt text](image.png)

*Evidence: Initial Kubernetes pod status showing both backend replicas in CrashLoopBackOff, including their restart counts.*

### Screenshot 2: Failed Registration Before Remediation

**Filename:** `DSO-W6-18-registration-failure-before-fix.png`

![alt text](image-1.png)

*Evidence: Frontend accessible through the browser, but account creation unsuccessful while the backend was unavailable.*

## 4. Investigation and Troubleshooting

The investigation followed a systematic approach using Kubernetes diagnostic commands.

### 4.1 Previous Container Logs

Command:

```bash
kubectl logs -n posturesec <backend-pod-name> --previous
```

The previous container logs revealed:

```text
Failed to start server: Error: getaddrinfo EAI_AGAIN posturesec-postgres
```

This indicated that the backend could not resolve the configured database hostname.

### 4.2 Pod Description and Events

The pod description revealed:

- Backend container termination with exit code 1.
- Repeated container restarts.
- CrashLoopBackOff status.
- Readiness probe failures due to connection refusal.
- Successful image pulls, ruling out an image-pull failure.

The `wait-for-db` init container had completed successfully, indicating that its database connectivity check could reach the configured database Service.

### Screenshot 3: Backend Logs

**Filename:** `DSO-W6-12-crashloop-logs.png`

![alt text](image-2.png)

*Evidence: Previous backend container logs showing the database hostname resolution error.*

### Screenshot 4: Pod Description and Events

**Filename:** `DSO-W6-13-backend-pod-description.png`

![alt text](image-3.png)
![alt text](image-4.png)
![alt text](image-5.png)
![alt text](image-6.png)
![alt text](image-7.png)
![alt text](image-8.png)
*Evidence: Container termination details, exit code, restart count, readiness probe failures and Kubernetes events.*

## 5. Root Cause Analysis

### 5.1 Configuration Mismatch

Inspection of the `posturesec-config` ConfigMap revealed the following configuration:

```yaml
data:
  DB_HOST: "posturesec-postgres"
  DB_PORT: "5432"
  PORT: "5000"
```

However, the actual PostgreSQL Kubernetes Service was named:

```text
posturesec-db
```

The backend was therefore attempting to resolve a hostname that did not correspond to the actual database Service.

### 5.2 Database Health Verification

The database itself was healthy.

Command:

```bash
kubectl exec -n posturesec posturesec-db-0 -- \
  pg_isready -U posturesec_user -d posturesec_db
```

Output:

```text
/run/postgresql:5432 - accepting connections
```

The PostgreSQL StatefulSet was ready, and its PersistentVolumeClaim was Bound with 10 GiB of storage.

The database Service also had a healthy endpoint pointing to the PostgreSQL pod.

### 5.3 Root Cause

The root cause was an incorrect database hostname configured in the backend ConfigMap.

The backend configuration referenced `posturesec-postgres`, while the actual Kubernetes Service was named `posturesec-db`.

Because the application could not resolve the configured hostname during startup, it failed to establish its database connection and exited with an error.

Kubernetes repeatedly restarted the failing container, resulting in the `CrashLoopBackOff` state.

**Root cause classification:** Application configuration error – incorrect Kubernetes Service hostname.

### Screenshot 5: ConfigMap Investigation

**Filename:** `DSO-W6-14-configmap-root-cause.png`

![alt text](image-9.png)
![alt text](image-11.png)

*Evidence: ConfigMap inspection showing the incorrect DB_HOST value.*

### Screenshot 6: PostgreSQL Service and Health

**Filename:** `DSO-W6-15-postgres-service-health.png`

![alt text](image-10.png)
![alt text](image-12.png)
*Evidence: PostgreSQL Service, healthy database endpoint and successful database readiness check.*

## 6. Remediation and Resolution

### 6.1 Configuration Correction

The database hostname in `k8s/posturesec.yaml` was corrected.

**Before:**

```yaml
DB_HOST: "posturesec-postgres"
```

**After:**

```yaml
DB_HOST: "posturesec-db"
```

Only the incorrect hostname was changed.

### 6.2 Apply the Updated Manifest

The updated Kubernetes manifest was applied:

```bash
kubectl apply -f k8s/posturesec.yaml
```

The ConfigMap was successfully configured.

### 6.3 Restart the Backend Deployment

The backend Deployment was restarted to ensure that the new ConfigMap value was loaded by the replacement containers.

```bash
kubectl rollout restart deployment/posturesec-backend -n posturesec
```

The rollout was monitored using:

```bash
kubectl rollout status deployment/posturesec-backend -n posturesec
```

Result:

```text
deployment "posturesec-backend" successfully rolled out
```

### Screenshot 7: Remediation Git Diff

**Filename:** `DSO-W6-16-remediation-configmap-diff.png`

![alt text](image-13.png)

*Evidence: Git diff showing the correction from posturesec-postgres to posturesec-db.*

## 7. Post-Remediation Verification

After remediation, the backend was checked using Kubernetes pod status, application logs, Service endpoints and Deployment status.

### 7.1 Backend Pod Health

Both backend replicas returned to a healthy state.

| Pod | Status | Ready | Restarts |
|---|---|---|---|
| posturesec-backend-967b755c4-68cf9 | Running | 1/1 | 0 |
| posturesec-backend-967b755c4-97dvz | Running | 1/1 | 0 |

The PostgreSQL and frontend pods also remained Running and Ready.

### 7.2 Backend Application Logs

Command:

```bash
kubectl logs deployment/posturesec-backend \
  -n posturesec --tail=50
```

Output:

```text
Database tables initialized
PostureSec backend running on port 5000
```

This confirmed that the backend successfully initialized its database tables and started listening on port 5000.

### 7.3 Backend Service Endpoints

Command:

```bash
kubectl get endpoints posturesec-backend -n posturesec
```

The backend Service returned two healthy endpoints:

```text
10.0.16.21:5000
10.0.16.22:5000
```

### 7.4 Deployment Status

Command:

```bash
kubectl get deployment posturesec-backend -n posturesec
```

Result:

| READY | UP-TO-DATE | AVAILABLE |
|---|---|---|
| 2/2 | 2 | 2 |

Both backend replicas were successfully deployed and available.

### Screenshot 8: Recovered Backend Pods

**Filename:** `DSO-W6-19-backend-recovered.png`
![alt text](image-14.png)
![alt text](image-15.png)
*Evidence: Both backend replicas Running and Ready with zero restarts.*

### Screenshot 9: Backend Logs and Endpoints

![alt text](image-16.png)

*Evidence: Successful database initialization, backend listening on port 5000 and two healthy backend Service endpoints.*

## 8. End-to-End Application Verification

Kubernetes health checks alone were not considered sufficient to confirm that the incident was fully resolved.

The application was tested through the frontend in a browser using the local port-forward:

```bash
kubectl port-forward -n posturesec svc/posturesec-frontend 8080:80
```

The frontend was accessed at:

```text
http://localhost:8080
```

### Before Remediation

The frontend loaded successfully, but account registration failed because the backend was unavailable.

### After Remediation

The frontend was refreshed, and a new test account was successfully created.

This confirmed that:

- The frontend was accessible.
- The backend was running and accepting requests.
- The backend could connect to PostgreSQL.
- The registration operation completed successfully.

### Screenshot 10: Successful Account Registration

**Filename:** `DSO-W6-20-registration-success.png`

![alt text](image-17.png)
![alt text](image-18.png)

*Evidence: Successful account registration after backend recovery.*

## 9. Lessons Learned

The incident provided practical experience in Kubernetes troubleshooting and application reliability.

Key lessons include:

1. **Service discovery matters:** Applications must use the correct Kubernetes Service names when communicating with other components.

2. **A healthy database does not guarantee application connectivity:** The database was healthy, but the backend could not resolve its configured hostname.

3. **Previous container logs are important:** Using `kubectl logs --previous` helped identify the actual startup failure.

4. **Readiness probes help protect application traffic:** The backend was not marked Ready while it was unable to serve requests.

5. **Init containers and application configuration must agree:** The database connectivity check and backend application should reference the same database hostname.

6. **ConfigMap changes require container refresh where environment variables are consumed at startup:** Restarting the Deployment ensured that the updated configuration was loaded.

7. **Application-level testing is essential:** Successful pod status and rollout completion should be followed by functional testing.

## 10. Git and Change Management

The remediation was made in the personal working branch:

```text
feature/obianuju-dso-w6-crashloopbackoff
```

The application change was limited to:

```text
k8s/posturesec.yaml
```

The corrected database hostname was staged separately from the Terraform infrastructure changes to keep the incident commit focused.

### Git Evidence

**Screenshot 11: Reviewed Git Diff**

![alt text](image-19.png)

*Evidence: The staged change contains only the corrected DB_HOST configuration.*


## 11. Final Incident Outcome

The CrashLoopBackOff incident was successfully resolved.

The incorrect database hostname was identified and corrected. The backend Deployment completed its rollout, both replicas returned to a healthy state, PostgreSQL remained operational, and frontend account registration succeeded.

| Verification | Final Result |
|---|---|
| Backend pods | 2/2 Running and Ready |
| Backend restarts | 0 |
| PostgreSQL | Running and accepting connections |
| PostgreSQL PVC | Bound |
| Backend Service endpoints | 2 healthy endpoints |
| Backend rollout | Successful |
| Frontend | Running and Ready |
| Account registration | Successful |

**Final Status: RESOLVED**

The incident demonstrated the importance of systematic troubleshooting, Kubernetes service discovery, configuration management, deployment verification and end-to-end application testing.