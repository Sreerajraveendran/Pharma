# PharmaCore: infrastructure report

**Status as of 17 December 2026** · AWS region eu-north-1 (Stockholm) · funded by $140 of AWS credits

## 1. Summary
PharmaCore is a pharmacy management web app: a React frontend and a FastAPI backend on PostgreSQL. It runs on AWS as a production-style study environment.

The infrastructure was first built by hand in the AWS console. It was then hardened into a private network, and finally brought under code:
- **Terraform** now manages **77 AWS resources**: 72 in the permanent layer and 5 in the on-demand load-balancer layer.
- **Ansible** is set up to configure the servers and deploy the app.
- **GitHub Actions** builds, tests, deploys and checks everything. It logs in to AWS through OIDC, so no long-lived keys are stored.

Key properties:
- The application server and the database have **no public IP addresses**.
- **No SSH** is used anywhere. Server access is only through AWS Systems Manager.
- **No secrets or account IDs** are in the public Git repository.
- The environment **shuts itself down every night**. Expensive parts are created only for a study session and deleted afterwards.

---

## 2. Architecture

```mermaid
flowchart LR
    user([Browser]) -- HTTPS --> cf[CloudFront<br/>+ SPA rewrite + security headers]
    cf -- "/* (private, OAC)" --> s3[(S3<br/>built React app)]
    cf -- "/api/* + secret header" --> alb[ALB<br/>created per session]
    subgraph vpc[VPC]
        alb --> app[App EC2 t3.micro<br/>private subnet, no public IP<br/>nginx + FastAPI in Docker]
        app -- "5432" --> rds[(RDS PostgreSQL<br/>private subnets)]
        app -- "outbound only" --> nat[NAT EC2 t4g.micro<br/>public subnet]
    end
    nat --> aws[ECR · SSM · CloudWatch · OS updates]
    gh([GitHub Actions]) -- OIDC --> iam[IAM role]
    sched[EventBridge Scheduler] -- "stop 23:30 IST" --> app & nat & rds
```

| Layer | Services |
|---|---|
| Edge | CloudFront (HTTPS, path routing, SPA rewrite function, security headers), private S3 bucket behind Origin Access Control |
| Entry for the API | Application Load Balancer. It accepts only requests carrying a secret `X-Origin-Verify` header from CloudFront and returns 403 for everything else |
| Compute | App EC2 (nginx with rate limiting and `/healthz`, plus FastAPI in Docker) in a private subnet. A NAT *instance* gives it outbound access at a fraction of a NAT Gateway's cost |
| Data | RDS PostgreSQL in a private DB subnet group, encrypted, not publicly accessible |
| Images | ECR, with a lifecycle policy that keeps only recent images |
| Config and secrets | SSM Parameter Store (`/pharmacore/prod/*`, with SecureString for secrets) |
| Operations | EventBridge Scheduler (nightly stop), CloudWatch alarms, SNS email alerts, CloudWatch Logs (optional), AWS Budgets |

---

## 3. Work completed

### Phase 1: First deployment (console)
- **Frontend:** S3 bucket plus CloudFront distribution, a CloudFront function for SPA routing, and a security-headers response policy.
- **API:** EC2 instance running nginx and FastAPI in Docker Compose. Images come from ECR, and the settings file is generated from SSM Parameter Store on each deploy.
- **Database:** RDS PostgreSQL.
- **CI/CD (GitHub Actions):**
  - backend tests against a real PostgreSQL service container, then image build and push to ECR, then deploy;
  - frontend build, then S3 upload with cache rules, then CloudFront invalidation.
  - Authentication is GitHub OIDC with a scoped IAM role, so no AWS access keys are stored in GitHub.

### Phase 2: Private network hardening
- Created **two private subnets** with their own route table. Their internet route points to a **NAT EC2 instance**: source/destination check off, iptables MASQUERADE.
- Moved the **app server into a private subnet** with no public IP.
- Moved **RDS into private subnets** through a snapshot and restore into a new private DB subnet group.
- Put an **ALB** between CloudFront and the app server. A shared secret header stops anyone from bypassing CloudFront.
- **Security groups** now form a chain: CloudFront prefix list → ALB → app → RDS, and the NAT accepts traffic only from the VPC.
- The **lab-control workflow** starts RDS, then the NAT, then the app, deploys the latest image, points CloudFront at the current ALB, and runs a smoke test. Its stop job stops everything and warns about a leftover ALB.

### Phase 3: Operations and cost control
- **Nightly auto-stop** (EventBridge Scheduler, 23:30 IST) for both EC2s and RDS. This also catches RDS restarting itself after 7 days.
- **Six CloudWatch alarms**, sent to SNS email:
  - EC2 CPU high, CPU credits low, status check failed;
  - RDS CPU high, memory low, storage low.
- CloudWatch log groups for the API and proxy containers, switched on with a single setting.
- An AWS Budgets alert, plus burstable instances in "standard" credit mode (no surprise CPU charges).

### Phase 4: Infrastructure as Code with Terraform
- **Remote state:** a versioned, private S3 bucket with native S3 state locking (`use_lockfile`), created by a small `bootstrap` stack.
- **Imported every existing resource** (67 at the time) into Terraform **with zero downtime and zero recreation**:
  - the method was import blocks, then generated configuration, then a hand-cleaned version;
  - each group of imports was only applied once the plan showed nothing to add, change or destroy.
- **Restructured into a production layout:**
  - **9 reusable modules:** security, network, app-server, database, registry, edge, github-oidc, operations, alb (plus ansible-transfer, added later).
  - **Per-environment root stacks** with separate state files:
    - `envs/dev/core` is the permanent layer;
    - `envs/dev/alb` is the on-demand load balancer, created and destroyed every session.
  - A `destroy` in the ALB stack can never touch the database or CloudFront.
  - **67 `moved` blocks** migrated the state to the new addresses without recreating anything.
- **Safety rails:**
  - `prevent_destroy` on RDS and CloudFront, and a final snapshot on RDS deletion;
  - `ignore_changes` where another process legitimately owns a field: AMI updates, user data, the DB password, and the CloudFront origin that lab-control updates.
- **Public-repo hygiene:**
  - account-specific values come from data sources or gitignored files (`terraform.tfvars`, `backend.hcl`);
  - the ALB's secret header is read from SSM at apply time.
- **CI (`terraform-checks`):** formatting, `validate` across all 4 stacks (a matrix job), TFLint, and a Checkov security scan.

### Phase 5: Configuration management with Ansible
- **Connection through AWS Session Manager** (`amazon.aws.aws_ssm`), so Ansible needs no SSH, open ports or keys. Files travel through a private S3 scratch bucket whose objects expire after 1 day. It is created by Terraform.
- **Dynamic inventory** finds the servers by their `Project` and `Role` tags, so no instance IDs are in Git and replaced servers are picked up automatically.
- **Four roles** replace the old one-shot shell scripts:
  - `common`: journald limits and swap;
  - `nat`: IP forwarding and NAT rules;
  - `docker`: engine and a pinned Compose plugin with checksum verification;
  - `pharmacore_app`: settings from SSM, ECR login, Compose deploy, health check with log output on failure.
- **Secrets never leave AWS.** The server reads them with its own IAM role, and every task that handles them has `no_log`.
- **Quality gate:** yamllint, syntax check, and ansible-lint's strictest ("production") profile all pass, and CI runs them on every change.
- **Status:** the tooling is installed and the inventory finds both servers. Playbook runs against the servers are the next step.

### Documentation
| Document | Content |
|---|---|
| `docs/AWS_ARCHITECTURE.md` | How the services connect, with diagrams |
| `docs/TERRAFORM_GUIDE.md` | Terraform concepts and the import/migration plan |
| `docs/ANSIBLE_GUIDE.md` | Ansible concepts and the rollout plan |
| `infra/README.md`, `ansible/README.md` | Layout, setup and everyday commands |
| Console guides | The original manual build steps |

---

## 4. Security measures
| Area | Measure |
|---|---|
| Network | App server and database have no public IPs. Security groups chain each tier to the one before it, and the database accepts traffic only from the app |
| Edge | Only CloudFront can read S3 (OAC) or reach the API (secret header on the ALB). HTTPS is enforced, with security headers on every response |
| Access | No SSH keys exist. Human and automation access is through SSM Session Manager, with IMDSv2 required on both instances |
| CI/CD | GitHub to AWS through OIDC with short-lived credentials. The IAM role is limited to specific buckets, instances, the distribution and the repository |
| Secrets | SSM Parameter Store (SecureString) only. Never in Git, never in CI logs (`no_log`, masked outputs) |
| Data | RDS storage encrypted, final snapshot on deletion, `prevent_destroy` in Terraform |
| Code | Checkov and TFLint scans on infrastructure changes, ansible-lint (production profile) on configuration changes |

## 5. Cost control
| Measure | Effect |
|---|---|
| NAT EC2 instance instead of a NAT Gateway | about $3/month instead of about $35/month, and it can be stopped |
| ALB created only per session (its own Terraform stack) | about $0.80 a day, paid only while studying |
| Nightly auto-stop of EC2 and RDS | Forgotten resources stop the same night |
| Burstable instances in standard credit mode, small gp3 disks, ECR image lifecycle | No surprise charges and minimal storage |
| Budget alert by email | Early warning on unexpected spend |

**Idle cost:** storage only (EBS, RDS storage, S3, snapshots), roughly $4 a month.

## 6. Automation (GitHub Actions)
| Workflow | Trigger | What it does |
|---|---|---|
| Backend | push/PR to `backend/`, `deploy/` | Tests with PostgreSQL, builds and pushes the image, deploys if the lab is running |
| Frontend | push/PR to `frontend/` | Type-check and build, upload to S3, invalidate CloudFront |
| Lab control | manual (start/stop) | Starts RDS, NAT and app in order, deploys, re-points CloudFront, smoke test; stops everything and warns about a leftover ALB |
| Terraform checks | changes to `infra/` | fmt, validate (4 stacks), TFLint, Checkov |
| Ansible checks | changes to `ansible/` | yamllint, syntax check, ansible-lint |

## 7. Repository layout
```
infra/
├─ bootstrap/            state bucket (run once)
├─ modules/              10 reusable modules
└─ envs/dev/core | alb   one folder per state
ansible/
├─ inventories/dev/      AWS tag-based inventory + group settings
├─ playbooks/            site.yml (full setup), deploy.yml (one release)
└─ roles/                common, nat, docker, pharmacore_app
.github/workflows/       backend, frontend, lab-control, terraform-checks, ansible-checks
```

## 8. Current state
| Item | State |
|---|---|
| Terraform `dev/core` | 72 resources, plan shows **no changes** (code matches AWS) |
| Terraform `dev/alb` | Empty: the ALB is destroyed, as expected between sessions |
| EC2 (app and NAT), RDS | **Stopped** (end of the last session) |
| Last end-to-end test (16 Dec) | Site 200, API 401 (expected without login): CloudFront → ALB → nginx → API → RDS working |
| Ansible | Built and linted, inventory verified. Server runs pending |

## 9. Next steps
1. **Ansible rollout:**
   - connection test, then NAT role, then app role;
   - each run as preview, then real run, then a re-run confirming no changes;
   - then switch CI deploys from the shell script to Ansible and retire the old scripts.
2. **One-click lab:** lab-control runs the ALB stack's `terraform apply`/`destroy` itself, removing a manual step, and a nightly auto-destroy acts as a safety net.
3. **Terraform plan on pull requests**, using a read-only AWS role.
4. **Hardening:**
   - RDS deletion protection;
   - default tags on all resources;
   - TFLint's AWS ruleset;
   - ECR scan-on-push.
5. **Known trade-offs, accepted for a study budget:**
   - single NAT and single app instance (no high availability);
   - single-AZ RDS;
   - HTTP between CloudFront and the ALB (fixing it needs a domain and certificate).

## 10. Lessons learned
- **Read every plan.** During the restructure, an availability-zone typo (`eu-north-11a`) would have **replaced 5 network resources**. The plan showed it before anything was applied.
- **Separate states by lifetime.** Putting the short-lived ALB in its own state makes destroying it routine and safe.
- **Order of operations matters.** An ALB target stays "unused" while its instance is stopped, so attaching it hung until the instance started. CloudFront also keeps pointing at a deleted ALB until lab-control updates it, which caused a 502 until it was re-run.
- **Keep the repository public-safe from day one.** IDs live in gitignored files or come from tags and data sources, and every commit was scanned.
