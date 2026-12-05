# Plan: Terraform + public/private EC2 + on-demand ALB

> Status: **plan only**. Nothing here is built yet. The current setup ([AWS_DEPLOYMENT_PLAN.md](AWS_DEPLOYMENT_PLAN.md)) keeps working until phase 5.

## Goal
1. **Bring the existing AWS setup under Terraform** (import it, don't rebuild it).
2. **Move the app EC2 (nginx + FastAPI) into a private subnet** with no public IP.
3. Add a **small public EC2 as a NAT instance** for the app's outbound traffic (ECR, SSM, CloudWatch, dnf). It can be stopped, unlike a NAT Gateway.
4. Put an **ALB in the public subnets**, in front of the private app EC2. Terraform **creates it when you start studying and destroys it when you stop**, so you only pay for the hours you use.

## Target architecture

```
Browser ─HTTPS─> CloudFront
                 ├─ /*      → S3 (OAC)                                         [unchanged]
                 └─ /api/*  → ALB (public)  + secret header X-Origin-Verify
                                │  SG: 80 from CloudFront prefix list
                                │  listener: header OK → forward, else 403
 Default VPC 172.31.0.0/16      ▼
 ├─ PUBLIC default subnets (eu-north-1a, eu-north-1b)   route: 0.0.0.0/0 → IGW
 │     ├─ ALB nodes (on demand: created/destroyed by infra/lab)
 │     └─ NAT EC2 t4g.nano (public IP, source/dest check OFF, stoppable)
 │                    ▲ outbound
 └─ PRIVATE subnet 172.31.48.0/20 (eu-north-1b)          route: 0.0.0.0/0 → NAT EC2 ENI
       └─ App EC2 t3.micro, no public IP
            nginx :80 → FastAPI :8000 ──5432──> RDS (not publicly accessible)
```

### Traffic flows
| Flow | Path |
|---|---|
| **User → app** | CloudFront → ALB (checks the secret header) → app EC2 :80 → nginx (rate limits) → FastAPI → RDS |
| **App → internet** | app EC2 → private route table → NAT EC2 (MASQUERADE) → IGW → ECR / SSM / CloudWatch |
| **Deploy** | GitHub Actions → `ssm send-command` → SSM agent on the app EC2 (through the NAT) → `deploy.sh` pulls from ECR (through the NAT) |
| **Lab start/stop** | GitHub Actions → `terraform apply/destroy infra/lab` + start/stop EC2 ×2 and RDS |

### What changes and what stays
| Item | Today | After |
|---|---|---|
| Infrastructure changes | Console clicks | **Terraform** (`infra/base`, `infra/lab`) |
| App EC2 | Public subnet, public IP | **Private subnet, no public IP** |
| `/api/*` origin | EC2 public DNS (updated with jq on every start) | **ALB DNS** (updated by Terraform on every start) |
| Who can reach the app EC2 | Any CloudFront IP | **Only the ALB** |
| Who can use the ALB | — | CloudFront IPs **and** requests carrying the secret header (that is, only your distribution) |
| RDS, S3, ECR, SSM, CloudWatch, security headers | — | Unchanged (imported into Terraform) |
| `docker-compose.prod.yml`, `deploy.sh`, `ship.sh` | — | Unchanged |
| `nginx-api.conf` | — | Small change: a `/healthz` location and a new real-IP setting (see phase 4) |

## Terraform layout (in this repo)

```
infra/
├─ base/                     # apply once, never destroy
│   ├─ providers.tf          # aws (eu-north-1) + aws.us_east_1 alias, S3 backend
│   ├─ imports.tf            # import blocks for the existing resources
│   ├─ network.tf            # private subnet, private route table, NAT EC2
│   ├─ security_groups.tf    # alb, app (ec2), nat, rds
│   ├─ compute.tf            # app EC2 (private), instance profiles
│   ├─ rds.tf
│   ├─ cdn.tf                # S3, OAC, CloudFront function, headers policy, distribution
│   ├─ ecr.tf  iam.tf  ssm.tf  monitoring.tf  scheduler.tf
│   ├─ lab_state.tf          # terraform_remote_state "lab" → ALB DNS (with default)
│   ├─ variables.tf  outputs.tf
│   └─ terraform.tfvars      # gitignored (IDs, account number)
└─ lab/                      # apply at start, destroy at stop
    ├─ providers.tf          # S3 backend, key lab/terraform.tfstate
    ├─ base_state.tf         # terraform_remote_state "base" → subnets, SGs, instance ID, secret
    ├─ alb.tf                # ALB, target group, attachment, listener + rules
    └─ outputs.tf            # alb_dns_name
```

**Why two roots:** `terraform destroy` in `infra/lab` can only delete the ALB pieces. RDS, S3, CloudFront and the rest are out of its reach.

**Kept in `base` on purpose** (all free or stoppable): the subnets, every security group (including the ALB's, which avoids "dependency violation" errors on destroy), the NAT EC2, the app EC2, and the secret header value.

**`.gitignore`:**
```
infra/**/.terraform/
infra/**/*.tfstate
infra/**/*.tfstate.*
infra/**/terraform.tfvars
infra/**/*.tfplan
```
Commit `.terraform.lock.hcl` and a `terraform.tfvars.example` that contains placeholders only.

## Phases

### Phase 0: Prerequisites
1. Install Terraform (1.10 or later) and run `aws login` on your PC.
2. Create the **state bucket** by hand, once: `pharmacore-tfstate-<random>`, with Block Public Access on, **versioning on** and SSE-S3 encryption.
3. The backend in both roots: `bucket = …`, `key = "base/terraform.tfstate"` (or `lab/…`), `region = "eu-north-1"`, `use_lockfile = true`.

### Phase 1: Import what already exists (`infra/base`)
1. Write `import` blocks. Start with **ECR only**, then add S3/CloudFront → IAM → security groups/EC2/RDS → SSM/Scheduler/CloudWatch/SNS. The resource types and import IDs are listed in the [import table](#import-table).
2. `terraform plan -generate-config-out=generated.tf` → move the generated code into the right files and clean it up.
3. Repeat `terraform plan` until it shows **only `to import`, with 0 add, 0 change and 0 destroy**. **Never apply a plan that says "must be replaced".**
4. `terraform apply`. This only records the resources in state; nothing in AWS changes.
5. Common fixes:
   - RDS: `lifecycle { ignore_changes = [password] }`.
   - EC2: `ignore_changes = [user_data, ami]`.
   - SSM **SecureString** values: don't import them. Keep them managed by hand so they never end up in state.
   - The CloudFront 5xx alarm needs `provider = aws.us_east_1`.

### Phase 2: Network additions (`infra/base`)
| Resource | Settings |
|---|---|
| `aws_subnet.private_1b` | `172.31.48.0/20`, `eu-north-1b`, `map_public_ip_on_launch = false` |
| `aws_route_table.private` + `aws_route_table_association` | **Explicit association**. Otherwise the subnet uses the default VPC's main route table, which is public |
| `aws_route.private_default` | `0.0.0.0/0` → `network_interface_id = aws_instance.nat.primary_network_interface_id` |
| `aws_iam_role.nat` + instance profile | `AmazonSSMManagedInstanceCore` only |
| `aws_instance.nat` | AL2023 **arm64**, `t4g.nano`, a default public subnet in 1b, `associate_public_ip_address = true`, **`source_dest_check = false`**, IMDSv2 required, `credit_specification { cpu_credits = "standard" }`, 8 GB gp3, user data below |

NAT user data:
```bash
#!/bin/bash
set -eux
dnf install -y iptables-services
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-nat.conf
sysctl --system
systemctl enable --now iptables
IFACE=$(ip route show default | awk '{print $5; exit}')
iptables -F FORWARD                          # drop the default "REJECT forwarded traffic" rule
iptables -t nat -A POSTROUTING -o "$IFACE" -s 172.31.0.0/16 -j MASQUERADE
iptables-save > /etc/sysconfig/iptables
```

### Phase 3: Security groups and the private app EC2 (`infra/base`)
| SG | Inbound | Notes |
|---|---|---|
| `pharmacore-alb` (new) | TCP 80 from prefix list `com.amazonaws.global.cloudfront.origin-facing` | Kept in `base`, so `lab` never creates or deletes security groups |
| `pharmacore-ec2` (edited) | TCP 80 from **`pharmacore-alb`** | The prefix-list rule is removed in phase 7 |
| `pharmacore-nat` (new) | All traffic from `pharmacore-ec2` | No SSH, no internet inbound |
| `pharmacore-rds` | TCP 5432 from `pharmacore-ec2` | Unchanged |

**New app EC2:** an instance can't change subnets, so Terraform creates `aws_instance.app` in `private_1b` with `associate_public_ip_address = false`, the same role (`pharmacore-ec2`), the same SG and the same `deploy/user-data.sh`. **Apply this after the NAT is running**, because user data installs Docker through it. Check it in **Fleet Manager → Online**.

**Secret header:** add `random_password.origin_verify` (32 characters) and output it as `sensitive = true`. CloudFront sends it as the `X-Origin-Verify` origin custom header, and the ALB listener checks it.

### Phase 4: The on-demand ALB (`infra/lab`)
| Resource | Settings |
|---|---|
| `aws_lb.api` | `internal = false`, **two default public subnets (1a + 1b)**, SG `pharmacore-alb`, `idle_timeout = 130` (PDF generation can take up to 120 s), `xff_header_processing_mode = "preserve"`, `drop_invalid_header_fields = true`, `enable_deletion_protection = false` (it must be destroyable) |
| `aws_lb_target_group.api` | HTTP :80, target type `instance`, health check `GET /healthz`, matcher `200`, interval 15 s, `deregistration_delay = 10` |
| `aws_lb_target_group_attachment` | `target_id` = the app instance ID (from base remote state), port 80 |
| `aws_lb_listener.http` | Port 80, **default action: fixed response 403** |
| `aws_lb_listener_rule.from_cloudfront` | Condition: `http_header X-Origin-Verify = <secret>` → **forward** to the target group |

**Changes in `deploy/nginx-api.conf`:**
- Add `location = /healthz { access_log off; return 200 "ok"; }`.
- Real client IP: with `preserve`, the ALB leaves CloudFront's `X-Forwarded-For` unchanged, so its **last entry is still the visitor's IP**. Keep `real_ip_header X-Forwarded-For; real_ip_recursive off;` and narrow `set_real_ip_from` to `172.31.0.0/16`, because only the ALB can reach nginx now.

**CloudFront → ALB origin:**
- `infra/base/lab_state.tf` reads `lab`'s output `alb_dns_name` with `terraform_remote_state`, using `defaults = { alb_dns_name = "lab-down.invalid" }`.
- The `/api/*` origin uses that value and adds the custom header `X-Origin-Verify`.
- Set the origin **response timeout to 60 s**, which is the maximum without a quota increase. The default is 30 s, which is shorter than slow PDF generation.
- After each `lab` apply, run `terraform -chdir=infra/base apply -target=aws_cloudfront_distribution.main`. Normally `-target` is avoided; here it deliberately limits CI to changing only the distribution.

### Phase 5: Switch traffic
1. Deploy the API to the new app EC2: update the `EC2_INSTANCE_ID` secret, then run `backend.yml` (or `ship.sh` by hand).
2. `terraform -chdir=infra/lab apply` → `terraform -chdir=infra/base apply -target=aws_cloudfront_distribution.main`.
3. Test it (see [Verification](#verification)).
4. **Rollback:** point the origin back to the old EC2 DNS in `base`, start the old EC2, and restore the old `EC2_INSTANCE_ID`.

### Phase 6: Automation
**New IAM role `pharmacore-terraform`** (GitHub OIDC, trusted only for `main` + a GitHub **Environment `lab`**):
- AWS managed `ReadOnlyAccess`, needed for refresh and remote state.
- Inline write permissions:
  - `elasticloadbalancing:*` (ALBs, target groups, listeners, rules)
  - `cloudfront:UpdateDistribution` and `cloudfront:GetDistributionConfig`
  - `s3:GetObject`, `s3:PutObject` and `s3:DeleteObject` on the state bucket
- It does **not** get IAM, RDS or EC2 create rights.

Keep `pharmacore-gha` for S3 sync, ECR push and SSM deploy, and remove its CloudFront update rights.

**`lab-control.yml`:**
| Step | start | stop |
|---|---|---|
| 1 | Start RDS → wait | `terraform -chdir=infra/lab destroy -auto-approve` |
| 2 | Start **NAT EC2** → wait for `instance-status-ok` | Stop the app EC2 and the NAT EC2 |
| 3 | Start the **app EC2** → wait | Stop RDS |
| 4 | `terraform -chdir=infra/lab apply -auto-approve` | — |
| 5 | `terraform -chdir=infra/base apply -target=aws_cloudfront_distribution.main -auto-approve` | — |
| 6 | `ship.sh … latest` → smoke test `/api/settings/status` | — |

**Safety nets:**
- **`lab-autodestroy.yml`**: a scheduled workflow (`cron: "0 18 * * *"`, which is 23:30 IST) that runs `terraform destroy` on `infra/lab`. EventBridge can't run Terraform, so this replaces it for the ALB.
- **EventBridge Scheduler:** the EC2 stop schedule now lists **both** instance IDs.
- **AWS Budgets:** add a $10 alert on the *Elastic Load Balancing* service, so a forgotten ALB shows up within a day.
- `backend.yml` deploys only if **both** EC2 instances are running.

**New GitHub Secrets/Variables:**
- `NAT_INSTANCE_ID` (secret)
- `TF_ROLE_ARN` (secret)
- `TF_STATE_BUCKET` (secret)

Remove `CF_API_ORIGIN_ID`.

### Phase 7: Clean up
1. **Terminate the old app EC2** after a day of testing.
2. Remove the CloudFront prefix-list rule from `pharmacore-ec2`.
3. Re-point the CloudWatch EC2 alarms at the new instance ID, all in Terraform. Optionally add a status-check alarm for the NAT EC2.
4. Update [AWS_ARCHITECTURE.md](AWS_ARCHITECTURE.md), [aws-console-setup.md](aws-console-setup.md) and [AWS_DEPLOYMENT_PLAN.md](AWS_DEPLOYMENT_PLAN.md).

## Import table
| Resource | Terraform type | Import ID |
|---|---|---|
| ECR repo / lifecycle | `aws_ecr_repository`, `aws_ecr_lifecycle_policy` | `pharmacore-api` |
| S3 bucket / policy / BPA | `aws_s3_bucket`, `aws_s3_bucket_policy`, `aws_s3_bucket_public_access_block` | bucket name |
| CloudFront distribution | `aws_cloudfront_distribution` | `E…` |
| CloudFront function | `aws_cloudfront_function` | `spa-rewrite` |
| OAC | `aws_cloudfront_origin_access_control` | OAC ID |
| Headers policy | `aws_cloudfront_response_headers_policy` | policy ID |
| Security groups / rules | `aws_security_group`, `aws_vpc_security_group_ingress_rule` | `sg-…` / `sgr-…` |
| EC2 (old app) | `aws_instance` | `i-…` |
| RDS | `aws_db_instance` | `pharmacore-db` |
| IAM roles | `aws_iam_role` | `pharmacore-ec2`, `pharmacore-gha`, `pharmacore-scheduler` |
| Inline policies | `aws_iam_role_policy` | `role:policy` |
| Policy attachments | `aws_iam_role_policy_attachment` | `role/policy-arn` |
| Instance profile | `aws_iam_instance_profile` | `pharmacore-ec2` |
| GitHub OIDC provider | `aws_iam_openid_connect_provider` | provider ARN |
| SSM (plain values only) | `aws_ssm_parameter` | `/pharmacore/prod/NAME` |
| Schedules | `aws_scheduler_schedule` | `default/name` |
| SNS / alarms / log groups | `aws_sns_topic`, `aws_cloudwatch_metric_alarm`, `aws_cloudwatch_log_group` | ARN / name / name |
| Budget | `aws_budgets_budget` | `ACCOUNT_ID:name` |

## Cost analysis
Approximate eu-north-1 on-demand prices. Check them in the AWS Pricing Calculator before you rely on them.

| Unit price | |
|---|---|
| t3.micro | about $0.0108 per hour |
| t4g.nano | about $0.0043 per hour |
| db.t4g.micro (RDS) | about $0.017 per hour |
| ALB | about $0.0225 per hour, plus about $0.008 per LCU-hour |
| Public IPv4 | $0.005 per hour per address |
| NAT Gateway (for comparison) | about $0.045 per hour, plus $0.045 per GB |
| gp3 | about $0.08 per GB-month |
| RDS gp2 storage | about $0.12 per GB-month |
| CloudWatch alarm | $0.10 per alarm per month |

### Study usage: 3 hours a day ≈ 90 hours a month
| Item | Today | New plan | Notes |
|---|---|---|---|
| App EC2 t3.micro | $0.97 | $0.97 | |
| App EBS 10 GB | $0.80 | $0.80 | Charged even when stopped |
| App public IPv4 | $0.45 | **$0** | Removed |
| NAT EC2 t4g.nano | — | $0.39 | |
| NAT EBS 8 GB | — | $0.64 | Charged even when stopped |
| NAT public IPv4 | — | $0.45 | |
| ALB hours | — | $2.03 | Only while the lab exists |
| ALB LCU | — | about $0.10 | Very low traffic |
| ALB public IPv4 (2 AZs) | — | $0.90 | |
| RDS compute | $1.53 | $1.53 | |
| RDS storage 20 GB | $2.40 | $2.40 | Charged even when stopped |
| CloudWatch alarms (7 → 8) | $0.70 | $0.80 | |
| ECR, S3, CloudFront, TF state | about $0.20 | about $0.25 | |
| **Total per month** | **about $7** | **about $11** | |
| **6 months** | **about $42** | **about $66** | Out of $140 in credits |

### What if something is left running?
| Mistake | Extra cost per month |
|---|---|
| ALB not destroyed (730 hours) | about **+$24** (ALB about $16.4, IPv4 about $7.3, LCU about $0.5). The nightly auto-destroy and the budget alert catch this |
| NAT EC2 not stopped | about +$5.5 |
| Everything left running 24/7 | about **$45 a month**, so the $140 lasts about 3 months |

### Compared with the other designs (study usage)
| Design | Per month | Can everything be stopped or destroyed? | Notes |
|---|---|---|---|
| Today (public EC2) | about $7 | ✅ | Cheapest; the app server is public |
| **This plan (on-demand ALB + NAT EC2 + private app)** | **about $11** | ✅ (ALB destroyed) | Teaches ALBs, private subnets, NAT and Terraform |
| CloudFront VPC Origin + NAT EC2 (no ALB) | about $8 | ✅ | Cheaper, but there's no ALB to learn |
| On-demand ALB + on-demand **NAT Gateway** | about $15 | ✅ (both destroyed) | Managed NAT; no NAT box to patch |
| ALB + NAT Gateway left running 24/7 | about $65+ | ❌ | Uses up the credits in about 2 months |

**Terraform itself is free.** It's a CLI on your PC and in GitHub Actions, and the state is stored in S3 for cents. No Terraform Cloud is needed.

## Verification
- `terraform plan` on `infra/base` shows **No changes** after the imports.
- **Fleet Manager:** the app EC2 is **Online** with **no public IPv4**, which proves NAT outbound works.
- `lab-control start` → the ALB target is **healthy** → `https://<dist>.cloudfront.net/api/settings/status` returns 200, 401 or 403.
- **Direct ALB access is blocked:** `curl http://<alb-dns>/api/settings/status` from your PC times out (SG). From another CloudFront distribution without the header it returns **403**.
- Login, an invoice PDF, a deep-link refresh, and **11 fast bad logins → 429**. The audit log shows **your** IP, not an ALB or CloudFront IP.
- `lab-control stop` → the ALB is gone from the console, both EC2s are stopped, and RDS is stopped.
- The next day, Cost Explorer shows **no Elastic Load Balancing charge** for the hours the lab was down.

## Risks and headaches
| Risk | Mitigation |
|---|---|
| A forgotten ALB (about $0.80/day) | Nightly `lab-autodestroy.yml`, the budget alert, and `lab-control stop` |
| Lost or corrupted state | S3 versioning and locking. Never edit state by hand |
| Console changes drift from Terraform | After phase 1, change infrastructure **only through Terraform** |
| A plan wants to **replace** RDS or EC2 | Stop, fix the code or add `ignore_changes`, and never auto-approve `base` except with `-target` |
| A broad CI role in a public repo | Separate `pharmacore-terraform` role, `main` plus an Environment with required reviewers, no IAM/RDS/EC2 create rights |
| The NAT EC2 is a single point of failure | Start it first; the existing EC2 status-check alarm covers it. If it's down, existing requests still work, but deploys fail |
| Start takes longer (RDS 5–10 min, ALB 3–5 min, CloudFront 3–5 min) | Expect about 12–15 minutes per `start` |
| Account IDs and resource IDs in a public repo | `terraform.tfvars` is gitignored, IDs live in GitHub Secrets, and the docs use placeholders |
