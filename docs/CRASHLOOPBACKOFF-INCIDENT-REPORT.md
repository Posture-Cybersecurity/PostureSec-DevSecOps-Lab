# INCIDENT REPORT

## A. Initial Incident

The backend deployment showed a backend container transition from `Running` to `Error`, followed by an automatic restart.

```text
posturesec-backend-6c89574c65-sk6q9    0/1     Error       0          61s
posturesec-backend-6c89574c65-sk6q9    0/1     Running     1 (4s ago)   64s
```

The incident was on pod `posturesec-backend-6c89574c65-sk6q9`.

The pod state showed a restart count of `1`:

```text
NAME                                  READY  STATUS    RESTARTS
posturesec-backend-6c89574c65-l5456  1/1    Running   0
posturesec-backend-6c89574c65-sk6q9  1/1    Running   1
```

Use this command to capture CrashLoopBackOff or restart-transition evidence:

```bash
kubectl get pod posturesec-backend-6c89574c65-sk6q9 \
  -n posturesec -w
```

## B. Investigation

The previous container logs showed a PostgreSQL duplicate-key error:

```bash
kubectl logs -n posturesec posturesec-backend-6c89574c65-sk6q9 \
  -c backend --previous
```

The relevant output was:

```text
Failed to start server: error: duplicate key value violates unique constraint "pg_type_typname_nsp_index"
    at /app/node_modules/pg/lib/client.js:631:17
    at process.processTicksAndRejections (node:internal/process/task_queues:0:30)
    at async Object.initDB (/app/src/db.js:19:5)
    at async start (/app/src/index.js:34:5)

code: 23505
Key (typname, typnamespace)=(posts, 2200) already exists.
constraint: pg_type_typname_nsp_index
```

The container terminated because Node.js called `process.exit(1)` after `initDB()` failed:

```text
Last State:
  Reason: Error
  Exit Code: 1
```

The Kubernetes pod description showed the backend container's last and current states:

```bash
kubectl describe pod -n posturesec posturesec-backend-6c89574c65-sk6q9 \
  | sed -n '/State:/,/Events:/p'
```

```text
State: Running
Ready: True
Restart Count: 1
Last State:
  Reason: Error
  Exit Code: 1
```

PostgreSQL was running during the incident:

```text
posturesec-db-0  1/1  Running  0
```

Relevant Kubernetes events were collected with:

```bash
kubectl get events -n posturesec --sort-by=.lastTimestamp | tail -15
```

The events showed that both backend replicas pulled and started image:

```text
ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-backend:ab0403d
```

The investigation identified two controlling areas:

- Backend startup initialization in [backend/src/db.js](../backend/src/db.js#L16)
- Two backend replicas in [k8s/posturesec.yaml](../k8s/posturesec.yaml)

## C. Root Cause Analysis

**What caused the failure?**

Both backend replicas concurrently executed database initialization. PostgreSQL attempted to create the same table type, `posts`, while concurrent initialization was in progress, producing PostgreSQL error `23505`.

**Which component or configuration was responsible?**

The `initDB()` startup routine in `backend/src/db.js` was responsible. The backend deployment configuration starts two replicas:

```text
spec:
  replicas: 2
```

**Why did the failure occur?**

Both replicas ran `CREATE TABLE IF NOT EXISTS` concurrently against the same PostgreSQL database. PostgreSQL catalog operations can race, even though the SQL statements are generally safe for a single initializer.

One replica detected a duplicate `pg_type` entry and failed. Node.js called `process.exit(1)`, and Kubernetes restarted the container. The restart began a new initialization attempt against the shared database.

**Evidence supporting the conclusion:**

- Previous container logs showed PostgreSQL error `23505`.
- The error specifically identified `pg_type_typname_nsp_index` and the existing `posts` type.
- The affected pod had a last termination state of `Error` with exit code `1`.
- The backend Deployment created two replicas.
- Both replicas connected to the same PostgreSQL database.
- The live catalog contained normal `posts`, `_posts`, and related table types after the application became healthy.
- Concurrent calls to `initDB()` passed after advisory-lock serialization was added.

## D. Remediation

The remediation transactionally serializes database initialization in [backend/src/db.js](../backend/src/db.js#L16):

```sql
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('posturesec:init-db'));
```

The existing DDL statements run inside the transaction:

```sql
COMMIT;
```

On an initialization error:

```sql
ROLLBACK;
```

The advisory lock ensures that only one backend process performs schema initialization at a time. The other replica waits, then executes the initialization serially rather than racing the first replica's PostgreSQL catalog operations.

The relevant committed diff is:

```diff
+ await client.query('BEGIN');
+ await client.query("SELECT pg_advisory_xact_lock(hashtext('posturesec:init-db'))");
...
+ await client.query('COMMIT');
  console.log('✅ Database tables initialized');
+ } catch (err) {
+   await client.query('ROLLBACK').catch(() => {});
+   throw err;
```

Lint validation:

```bash
cd backend
npm run lint
```

A concurrent live-database probe passed:

```text
✅ Database tables initialized
✅ Database tables initialized
concurrent init passed
```

Commit:

```text
fc4f7988a2400812067f91d0a37c5de418133675
```

### Deployment Caveat

The cluster rollout restarted image `ab0403d`. The source fix must be rebuilt and pushed into a new image before the cluster rollout can prove that the advisory-lock implementation is deployed.

## E. Successful Recovery

The deployment was restarted and the rollout completed:

```bash
kubectl rollout restart deployment/posturesec-backend -n posturesec
kubectl rollout status deployment/posturesec-backend -n posturesec
```

Result:

```text
deployment "posturesec-backend" successfully rolled out
```

Both replacement pods were running and ready:

```text
NAME                                  READY   STATUS    RESTARTS
posturesec-backend-54c99f7986-gnhgc   1/1    Running   0
posturesec-backend-54c99f7986-vfbf2   1/1    Running   0
```

Both replicas started successfully:

```bash
kubectl logs -n posturesec -l app.kubernetes.io/name=posturesec-backend --tail=20
```

```text
✅ Database tables initialized
🚀 PostureSec backend running on port 5000
✅ Database tables initialized
🚀 PostureSec backend running on port 5000
```

The application health endpoint returned successfully:

```bash
kubectl run posturesec-check \
  --namespace posturesec \
  --rm -it \
  --restart=Never \
  --image=curlimages/curl \
  -- curl -fsS http://posturesec-backend:5000/api/health
```

Response:

```json
{"status":"ok","message":"PostureSec API is operational 🛡️"}
```

This evidence confirms operational cluster recovery. It does not prove that the new advisory-lock source fix was included in the image that was rolled out; that requires rebuilding, pushing, and deploying a new image containing the committed source.

## F. Git Submission

```text
Branch: feature/delta/maxwell/inc-006-crashloopbackoff-warroom
Commit: fc4f7988a2400812067f91d0a37c5de418133675
Commit message: customization completed
Working tree: Clean
Remote: origin
```

No push command or pull-request creation was included in the evidence, so the pushed branch link and pull-request status should be confirmed before final ticket submission.
