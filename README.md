# DevOps Task Service

A small HTTP service built for the DevOps end-to-end task. It serves the required API, emits JSON logs to stdout, and exposes Prometheus metrics.

## Endpoints

- `GET /` returns `{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}`.
- `GET /health` returns a liveness/readiness response; it returns an unavailable status during shutdown.
- `GET /metrics` exposes request and error counters plus a request latency histogram.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `8080` | Listen port |
| `LOG_LEVEL` | `info` | Minimum JSON log severity: `debug`, `info`, `warn`, or `error` |
| `ENVIRONMENT` | `development` | Environment value included in JSON logs |
| `APP_VERSION` | `1.0.0` | Version returned by `GET /` |

The process handles `SIGTERM` and `SIGINT` by stopping acceptance of new connections and allowing active connections to close.

## Prerequisites

- Docker Engine/Desktop with Docker Compose V2 for container and monitoring workflows.
- Node.js 24 or later and npm for local development.
- Terraform 1.10 or later for the AWS IaC checks; AWS credentials are only needed for AWS plan/deploy workflows.
- `kubectl` and a local cluster such as kind, minikube, or k3d for live Kubernetes validation.
- Bash and systemd on Linux for the host health automation and timer.

## Local development

Requires Node.js 24 or later.

```sh
npm ci
npm run lint
npm test
npm run test:coverage
npm start
```

`npm ci` installs the exact dependency versions in `package-lock.json` and is preferred when reproducing the checked-in dependency tree. `npm install` is appropriate when intentionally changing dependencies. ESLint is the only application development dependency; runtime code uses Node.js built-ins.

## Container

```sh
docker compose up --pull always --build
```

The service is published at `http://localhost:8080`. Compose applies a restart policy, health check, and CPU/memory limits. The image uses a digest-pinned Node Alpine base and runs as UID/GID 10001. Its dependencies are installed using `npm ci` and the committed lockfile. Image size varies by platform and base image; inspect the built image locally with `docker image inspect devops-task-service:local --format '{{.Size}}'`.

## CI/CD workflows

`.github/workflows/ci.yml` runs for pull requests and is called as a required quality-gate workflow by `.github/workflows/deploy.yml` on pushes to `main`. It runs ESLint, unit tests with Node's coverage report, Hadolint, ShellCheck, Terraform checks, builds the container, and runs Trivy with `CRITICAL` severity as a failing gate. `package-lock.json` pins the JavaScript dependency tree used by `npm ci`. Node 24 is used consistently by local development, CI, and the container.

`.github/workflows/deploy.yml` runs on pushes to `main` and supports manual dispatch. It calls the CI workflow as a required quality-gate dependency before publishing; failed tests or Critical-severity image findings prevent release. It builds and pushes `linux/amd64` and `linux/arm64` images to GHCR with BuildKit GitHub Actions layer cache. Images receive both a `sha-<full-commit-sha>` tag and the semantic version from `package.json`; deployment uses the commit tag. `latest` is not used as the deployment reference. Deployment runs through AWS Systems Manager (SSM), smoke-tests `/health` on the EC2 host, and restores the previously running image if the new service health check fails.

### GitHub repository configuration

Set these repository **Actions variables** under **Settings → Secrets and variables → Actions → Variables**:

| Variable | Required value |
|---|---|
| `AWS_ROLE_ARN` | IAM role ARN trusted for GitHub Actions OIDC and scoped to the repository/main branch |
| `AWS_REGION` | AWS region containing the deployment instance |
| `EC2_INSTANCE_ID` | Instance ID of the target EC2 host |
| `APP_URL` | Terraform `app_url` output, used by the workflow's external `/health` smoke test |

No long-lived AWS access key or GitHub secret is needed. The workflow uses `GITHUB_TOKEN` for GHCR and GitHub OIDC to assume the AWS role. Configure the role trust policy for this GitHub repository/ref and grant only the SSM `SendCommand` and command-status read permissions for the deployment target and `AWS-RunShellScript` document.

Make the GHCR package public after its first publish so the EC2 host can pull it without registry credentials. If policy requires a private package, configure read-only GHCR authentication on the instance; do not pass registry credentials through SSM commands.

The EC2 instance must be online and managed by Systems Manager, have the SSM Agent and Docker installed, have an instance profile permitting SSM managed-instance access, and have outbound access to GHCR and SSM endpoints. Allow inbound TCP port 8080 from intended clients. The deploy script uses `curl`, `bash`, and `base64` on the host. The previous image must remain locally available for rollback. The deploy job runs only when all four AWS Actions variables are set; otherwise image publishing may succeed while EC2 deployment is skipped.

## AWS infrastructure with Terraform

The reusable module in `terraform/` provisions a configurable EC2 instance in a selected or default VPC, a security group allowing only the application ingress port, HTTPS egress, DNS egress limited to the selected VPC CIDR, an instance profile for SSM and CloudWatch Logs, a retained CloudWatch log group, and an OIDC role for this repository's deployment workflow. The instance installs Docker and starts the configured GHCR image; Docker's `awslogs` driver sends stdout/stderr to the configured log group. IMDSv2 is required and the root volume is encrypted. No long-lived AWS keys are stored or used by the code.

### Remote state setup

Terraform's S3 backend uses native S3 state locking (`use_lockfile = true`), supported by Terraform 1.10 or later. Bootstrap the versioned, encrypted, public-access-blocked state bucket and the account-level GitHub Actions OIDC provider once using `terraform/bootstrap/` and an AWS identity available locally or in a protected infrastructure workflow. The OIDC provider is shared across environments; do not create a second copy if one already exists in the account.

```sh
terraform -chdir=terraform/bootstrap init
terraform -chdir=terraform/bootstrap apply -var='state_bucket_name=YOUR_GLOBALLY_UNIQUE_BUCKET' -var='aws_region=us-east-1'
```

Copy `terraform/backend-staging.hcl.example` or `terraform/backend-production.hcl.example` to the corresponding untracked `backend-<environment>.hcl`, replace the bucket name, and initialize the main module with the matching backend config. Keep these backend config files out of version control if they contain account-specific details.

### Provision staging or production

Copy the relevant `terraform/{staging,production}.tfvars.example` file to an untracked environment tfvars file. Set the GitHub repository as `owner/name`, use a real GHCR image tag, and restrict `allowed_app_cidrs` to the minimum trusted client CIDR (the sample uses a documentation-only IP range). The module intentionally requires an ingress CIDR rather than defaulting to public access.

```sh
terraform -chdir=terraform init -backend-config=backend-staging.hcl
terraform -chdir=terraform plan -var-file=staging.tfvars
terraform -chdir=terraform apply -var-file=staging.tfvars
terraform -chdir=terraform output
```

Use the production backend key and production tfvars for production; each environment has separate remote state. Use `terraform destroy -var-file=staging.tfvars` after test deployment when the environment is no longer needed. The state bucket is protected from accidental destroy and should be retained.

Copy the Terraform outputs `github_deploy_role_arn`, `instance_id`, and `app_url` into GitHub Actions variables as `AWS_ROLE_ARN`, `EC2_INSTANCE_ID`, and `APP_URL` respectively, and set `AWS_REGION` to the selected region. The IAM trust policy restricts OIDC to this repository's `main` ref; its policy permits sending `AWS-RunShellScript` to the created instance and reading SSM command status. The instance profile uses SSM managed-instance access plus scoped CloudWatch log-stream write permissions.

The EC2 instance type is configurable per environment (`t3.micro` in examples); verify current regional Free Tier eligibility and quotas before applying. The default VPC public subnet is used for straightforward bootstrap and public HTTP service access. HTTPS egress remains open to reach public SSM, GHCR, and package endpoints; DNS egress is scoped to the VPC CIDR. Security groups cannot restrict HTTPS by hostname, so this still permits connections to any public IPv4 destination on port 443. For production, use VPC endpoints or a controlled egress proxy, private subnets, and restricted ingress. Supply explicit VPC/CIDR inputs and verify DNS resolution and required endpoint access before applying.

The CI workflow requires no repository secrets. It also runs Terraform formatting and validation without contacting an AWS account. Dockerfile lint uses Hadolint; both `scripts/deploy-remote.sh` and `scripts/system_health.sh` are checked with ShellCheck.

## Deployment safety and rollback

The remote script pulls and starts the candidate on a loopback-only temporary port, waits for `/health`, then replaces the active container. If post-switch health fails it restores the previous image reference and checks the rollback. A failed deployment or rollback returns a non-zero SSM status, failing the workflow.

## Image security and operations

The multi-stage Dockerfile installs runtime dependencies in the build stage and copies only runtime files into the final image. The final image has an HTTP health check and OCI metadata labels. `.dockerignore` excludes local dependencies, repository metadata, environment files, tests, Terraform/Kubernetes sources, screenshots, and documentation from the build context.

## Local observability stack

The separate `docker-compose.monitoring.yml` adds all six required components: Prometheus, Grafana, Loki, Grafana Alloy, Node Exporter, and cAdvisor. The app joins the internal observability network. Only Grafana publishes a monitoring-stack port to the host (`3000`); Prometheus, Loki, Alloy, Node Exporter, and cAdvisor are internal-only. Prometheus retains metrics for **15 days**; Loki retains logs for **7 days (168 hours)**. All component image references use explicit version tags.

### Start and sign in

Set `GRAFANA_ADMIN_USER` and `GRAFANA_ADMIN_PASSWORD` in the shell environment (or copy `observability/.env.example` to an untracked `.env` and replace the example value), then start the app and monitoring profile:

```sh
# Bash
export GRAFANA_ADMIN_PASSWORD='provide-a-unique-local-password'
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml --profile monitoring up --pull always -d --build
```

```powershell
# PowerShell
$env:GRAFANA_ADMIN_PASSWORD = Read-Host 'Grafana admin password'
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml --profile monitoring up --pull always -d --build
```

Grafana is at `http://localhost:3000`; sign in with `admin` (or set `GRAFANA_ADMIN_USER`) and the environment-provided password. The password is required by Compose, is not stored in the repository, and `.env` files are ignored by Git. Stop this project with the same Compose file arguments and `down`; persistent metrics, logs, and Grafana data are in named volumes.

Prometheus scrapes the app `/metrics`, Node Exporter, and cAdvisor every 15 seconds. Grafana data sources and dashboards are provisioned from `observability/grafana/provisioning/` and `observability/grafana/dashboards/`; no UI setup is required. Three JSON dashboards are provisioned: Application Overview, Host Overview, and Container Overview. The Application dashboard places error/warning Loki logs beside request/error/latency panels. Prometheus alert rules are in `observability/prometheus/alerts.yml`.

### Dashboard screenshots

The dashboard JSON is committed and provisioning is automatic. Live screenshots captured from Grafana with the local stack are committed at:

- ![Application Overview dashboard](observability/screenshots/application.png)
- ![Host Overview dashboard](observability/screenshots/host.png)
- ![Container Overview dashboard](observability/screenshots/containers.png)

The captures show the Docker Desktop Linux VM. Its cAdvisor may expose only an aggregate cgroup in this environment, so container panels can show aggregate rather than per-container series; on Linux hosts, cAdvisor typically exposes individual container series and limits.

### Investigate an error spike

1. In **Application Overview**, compare the error-rate and request-rate panels by route; check whether latency p95/p99 rose at the same time.
2. Use the adjacent Loki panel, or Explore with `{job="docker", level=~"error|warn"} | json`, and narrow the time range to the spike. Parsed `path` and `status` remain filterable fields; `level` is the only extracted index label to limit cardinality.
3. Correlate the affected route and time with container CPU/memory on **Container Overview** and host saturation on **Host Overview**. Inspect the app container logs and recent deployment/change history to distinguish an application error from resource pressure or an operational change.
4. Check the Prometheus alerts and scrape targets; if the app target is down, check container health/logs before treating a missing metric series as zero traffic.

### Alert thresholds and rationale

| Alert | Threshold and duration | Rationale |
|---|---|---|
| `AppInstanceDown` | `up == 0` for 2 minutes | Tolerates a brief restart or one missed scrape while identifying persistent loss of app telemetry. |
| `AppHighErrorRate` | Per-environment error ratio above 5% for 5 minutes | Separating environments avoids combining local and other environment traffic; the delay filters isolated errors while sustained user-visible failures warrant investigation. |
| `HostDiskUsageHigh` | Non-ephemeral filesystem above 80% for 10 minutes | Provides time to clean/expand storage before exhaustion; excludes temporary and container overlay filesystems. |
| `ContainerMemoryNearLimit` | Above 90% of limit for 5 minutes | Warns before OOM termination while filtering out unlimited containers. |

### Log label cardinality and host access

Alloy discovers containers through Docker's API socket and reads their logs. It parses app JSON fields (`level`, `path`, `status`), indexes only `level` plus the fixed `job=docker` label, and leaves path/status as parsed fields for query-time filtering. A LogQL filter on the fixed `environment=local` JSON field scopes the app logs without indexing that field. This avoids creating a time series per URL/status combination. Mounting `/var/run/docker.sock` read-only still grants powerful Docker API visibility/control; treat Alloy as a trusted host-level agent and do not expose its HTTP UI externally.

Node Exporter gets read-only mounts of `/proc`, `/sys`, and the host root for host CPU, memory, filesystem, and network metrics. cAdvisor is privileged and receives read-only host filesystem, Docker runtime, kernel, and disk mounts plus `/dev/kmsg`; these are required for container/cgroup and device metrics but grant broad host visibility. Keep both agents on the internal network and use a dedicated, access-controlled development host. Docker Desktop reports its Linux VM view, not all native Windows/macOS host metrics. These settings are for local assessment, not hardened multi-tenant production.

### Data persistence and Compose usage

Named volumes persist Prometheus TSDB (15d retention), Loki data (7d retention), Grafana state, and Alloy positions. Prometheus and Loki enforce retention; size the local disk for the configured periods. Container discovery includes containers reachable through the mounted Docker daemon, so Alloy may collect logs from other local projects as well.

## Linux system health automation

`scripts/system_health.sh` collects CPU, memory, every filesystem reported by `df`, load average, and the top five processes by memory. It appends timestamped text by default or one JSON record with `--json`; set `HEALTH_LOG_FILE` to change the log location. Rotation defaults to a 1 MiB active file and five numbered archives (`.1` through `.5`), configurable with `HEALTH_LOG_MAX_BYTES` and `HEALTH_LOG_ROTATIONS`.

Threshold defaults are disk 80%, CPU 90%, and memory 85%. Override them with `--disk`, `--cpu`, or `--mem` (integer 0-100). Text mode prints `[WARNING]` lines; JSON mode contains the warning objects in `warnings`. Exit status is 0 when healthy, 1 for a threshold warning, and 2 when CPU or memory reaches at least 10 percentage points above its threshold. Invalid arguments or missing required tools also return 2.

```sh
scripts/system_health.sh
scripts/system_health.sh --disk 80 --cpu 90 --mem 85 --json
scripts/system_health.sh --help
```

A systemd oneshot service and timer are provided in `systemd/`. Install the script and units, then enable the timer:

```sh
sudo install -m 0755 scripts/system_health.sh /usr/local/sbin/system_health.sh
sudo install -m 0644 systemd/system-health.service /etc/systemd/system/system-health.service
sudo install -m 0644 systemd/system-health.timer /etc/systemd/system/system-health.timer
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
systemctl list-timers system-health.timer
journalctl -u system-health.service
```

The timer starts after boot, then runs every five minutes. The service uses root because host-wide process and filesystem inspection can require elevated access; restrict the installed script and log directory to administrators. Its exit code remains available to systemd/monitoring integrations; warning messages are written to the journal and the timestamped report goes to `/var/log/devops-task/health_log.txt`.

## Architecture

```mermaid
flowchart LR
  client[Client] -->|HTTP 8080| app[Node.js service]
  app -->|stdout JSON logs| alloy[Grafana Alloy]
  app -->|/metrics| prometheus[Prometheus]
  alloy --> loki[Loki]
  nodeexp[Node Exporter] --> prometheus
  cadvisor[cAdvisor] --> prometheus
  prometheus --> grafana[Grafana]
  loki --> grafana
  source[Git push or pull request] --> ci[GitHub Actions CI]
  ci -->|required workflow gates| publish[Release workflow]
  publish -->|SHA and version tags| registry[GHCR]
  registry -. optional AWS assessment deployment .-> ec2[EC2 via SSM]
  source -. optional local assessment .-> k8s[Kubernetes cluster]
```

The local app and monitoring stack are runnable without AWS. The release workflow's EC2 deploy job is skipped unless all required AWS repository variables are configured; AWS provisioning is not required for local development or Kubernetes use.

## Design decisions and trade-offs

- The app uses Node's built-in HTTP module to keep the runtime dependency set small; routing and metrics behavior are implemented in project code.
- Request counters and histogram state are in memory, so they reset on process restart. Prometheus scrape history is the monitoring source, not durable business data.
- The Docker build uses a multi-stage, digest-pinned Node Alpine image and `npm ci` for repeatable installs. Regular base-image refresh and vulnerability scans remain necessary.
- Monitoring uses Prometheus for time-series data and Loki for logs. Alloy indexes only bounded labels; cAdvisor is privileged and Alloy has Docker socket access, so this stack is for a trusted host, not an untrusted multi-tenant environment.
- Local host metrics on Docker Desktop describe its Linux VM and may not match native Windows/macOS metrics. Per-container cAdvisor detail depends on host support.
- Terraform keeps the EC2 example low-resource and uses SSM/OIDC instead of SSH keys, at the cost of requiring AWS account setup and outbound access to SSM, GHCR, and package services.

## Approximate AWS monthly cost (illustrative)

The Terraform example describes one always-on `t3.micro` EC2 instance, an 8 GiB gp3 root disk, one public IPv4 address, CloudWatch log ingestion/storage, and S3 Terraform state. Exact prices depend on region, current account Free Tier eligibility, usage, log volume/retention, outbound transfer, and taxes. A planning estimate is approximately **$8–$20/month before account-specific credits**, assuming a 30-day month, continuous Linux `t3.micro` use in us-east-1, one 8 GiB gp3 disk, one public IPv4 address, low CloudWatch ingestion, and negligible S3 state/data transfer. AWS's published examples price public IPv4 at $0.005/hour (about $3.60 per 30-day month) and gp3 storage at $0.08/GB-month (about $0.64 for 8 GiB); the estimate allows a broad range for EC2 and CloudWatch, whose exact totals depend on current regional pricing and actual log volume. It excludes NAT Gateway, load balancer, snapshots, taxes, and unusual egress. This is not a quote; check https://calculator.aws/#/addService before provisioning.

## Future improvements

- Add alert notification routing and test delivery.
- Add tests for signal-driven shutdown, invalid environment values, and log JSON shape.
- Pin GitHub Actions to reviewed commit SHAs and add artifact provenance/SBOM generation if required by the deployment policy.
- For production, move EC2 into private subnets, add controlled egress and TLS ingress, and replace public HTTP exposure with an approved edge.
- Test the Kubernetes rollout, HPA metrics, service routing, and rollback on a local cluster before presenting them as runtime-verified.

## AI tool usage disclosure

Gordon, Docker's AI assistant, was used to help inspect the repository, explain project concepts, and suggest code/configuration improvements. The project owner should review, understand, test, and take responsibility for all submitted changes and generated text.

## Kubernetes deployment

The manifests in `k8s/` define the `devops-task` namespace, two-replica rolling Deployment, ClusterIP Service, NGINX Ingress, ConfigMap, Secret resource placeholder, and CPU HPA. The pods run as UID/GID 10001 with a read-only root filesystem, dropped Linux capabilities, no privilege escalation, and the RuntimeDefault seccomp profile. Requests and limits are set; HPA scaling requires a cluster metrics API such as metrics-server.

### Local kind setup and access

These commands build and load the local image. Set up a local cluster first if one is not already available:

```sh
kind create cluster --name devops-local
# Build/load the same image tag used in k8s/deployment.yaml.
docker build -t devops-task-service:1.0.0 .
kind load docker-image devops-task-service:1.0.0 --name devops-local
kubectl apply -k k8s/
# Optional single-manifest alternative after prerequisites are present:
kubectl apply -f k8s/deployment.yaml
kubectl rollout status deployment/devops-task-service -n devops-task --timeout=180s
kubectl get deployment,pods,service,hpa -n devops-task
kubectl port-forward -n devops-task service/devops-task-service 8080:80
```

Then check `http://localhost:8080/health`. The Ingress manifest targets the `nginx` class and host `devops-task.local`; install an Ingress controller and map that host to the controller address before relying on Ingress. Port-forward is the local alternative and needs no controller.

### Kubernetes Secret handling

`k8s/secret.yaml` creates an empty placeholder and contains no credentials. Do not put secret values in manifests, Git, or command-line literals. If a local integration needs the illustrative `OPTIONAL_API_TOKEN` key, enter it into an environment variable from a secure prompt or secret manager, then create/update the Secret from that variable:

```sh
# Populate OPTIONAL_API_TOKEN securely in the current shell first.
kubectl create secret generic devops-task-secrets -n devops-task \\
  --from-literal=OPTIONAL_API_TOKEN="$OPTIONAL_API_TOKEN" \\
  --dry-run=client -o yaml | kubectl apply -f -
```

For production, use an external secrets manager/controller and encryption at rest rather than storing plaintext Secret values in source control.

### Rolling update and rollback

Build and load a new version, change the Deployment image, and watch the rollout. `maxUnavailable: 0` keeps the existing ready replicas serving until replacements become ready; the readiness probe gates traffic. A sample command sequence is:

```sh
docker build -t devops-task-service:1.0.1 .
kind load docker-image devops-task-service:1.0.1 --name devops-local
kubectl set image deployment/devops-task-service app=devops-task-service:1.0.1 -n devops-task
kubectl set env deployment/devops-task-service APP_VERSION=1.0.1 -n devops-task
kubectl rollout status deployment/devops-task-service -n devops-task
kubectl rollout history deployment/devops-task-service -n devops-task
kubectl rollout undo deployment/devops-task-service -n devops-task
kubectl rollout status deployment/devops-task-service -n devops-task
```

Expected output shape (revision numbers and pod names vary by cluster):

```text
Waiting for deployment "devops-task-service" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task-service" successfully rolled out
deployment.apps/devops-task-service image updated
deployment.apps/devops-task-service rolled back
```

Verify the running image and health endpoint after rollout/rollback with `kubectl describe deployment -n devops-task devops-task-service`, `kubectl get pods -n devops-task`, and the port-forward health check above. Do not treat the illustrative output as evidence of a rollout on this repository's cluster; record actual terminal output when running the commands.

### EKS production differences

Use an EKS-supported ingress controller or AWS Load Balancer Controller with TLS and DNS, not a local `kind` Ingress setup. Store secrets in AWS Secrets Manager or Parameter Store and mount/sync them using an approved controller. Enable managed node groups or Karpenter for node autoscaling, and use IAM Roles for Service Accounts (IRSA) or EKS Pod Identity for pod-level AWS permissions. Add network policies, private subnets, restricted security groups, image digest pinning, PodDisruptionBudgets, cluster autoscaler capacity planning, and centralized logs/metrics/alerts. Keep the HPA but ensure metrics-server or a custom metrics adapter is installed.
