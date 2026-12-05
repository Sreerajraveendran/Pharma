# Terraform for PharmaCore: how it works and the complete switch-over plan

Read this before you touch `infra/`. Part 1 teaches how Terraform works, using this project's own resources as the examples. Part 2 is the step-by-step plan for moving the whole AWS setup from console clicks to Terraform. Each step says which concept it teaches.

> **Public repo rule:** no account IDs, instance IDs, ARNs with account numbers, or secrets in any committed file. Real values go in `terraform.tfvars` (gitignored), GitHub Secrets, or SSM.

---

# Part 1: How Terraform works

## 1.1 The core idea: desired state
In the console you say *"do this"*: create a subnet, add a rule, start an instance. In Terraform you say *"this is what should exist"*, and Terraform works out what to do to get there.

```
 your .tf files            Terraform state             real AWS
 (what you WANT)   ──▶    (what Terraform last   ◀──▶  (what actually
                           SAW / created)               EXISTS)
                │                 │                       │
                └──────── terraform plan compares all three ┘
                          and prints the difference
```

- **Code (`.tf` files)** is the desired state. You write it and commit it.
- **AWS** is the real state.
- **The state file (`terraform.tfstate`)** maps each block in your code to a real AWS object. For example, `aws_instance.app` ↔ `i-0abc…`. Without it, Terraform wouldn't know which instance "app" means.

## 1.2 The workflow you will use every day
| Command | What it does | Touches AWS? |
|---|---|---|
| `terraform init` | Downloads the AWS provider, connects to the state backend | No (reads state) |
| `terraform fmt` | Formats your code | No |
| `terraform validate` | Checks syntax and references | No |
| `terraform plan` | Shows what *would* change | Read only |
| `terraform apply` | Shows the plan again, then makes the changes after you type `yes` | **Yes** |
| `terraform destroy` | Deletes everything in **this root's** state | **Yes** |
| `terraform state list` / `state show X` | Shows what Terraform tracks | No |
| `terraform output` | Prints the outputs (for example the ALB DNS name) | No |
| `terraform console` | An interactive prompt for trying expressions | No |

**How to read a plan:**
```
  + create          a new resource will be made
  ~ update in-place an attribute changes, the resource stays (safe)
  - destroy         the resource will be DELETED
-/+ replace         deleted then recreated: "forces replacement" (danger for RDS/EC2)
  <= read           a data source is read
```
At the bottom of every plan: `Plan: 1 to add, 0 to change, 0 to destroy.` **Read that line every time.**

## 1.3 The building blocks (HCL)
```hcl
# PROVIDER: the plugin that talks to the AWS API
provider "aws" {
  region = "eu-north-1"
  default_tags { tags = { Project = "pharmacore", ManagedBy = "terraform" } }
}

# RESOURCE: something Terraform creates and owns
#   type             local name (only used inside the code)
resource "aws_security_group" "alb" {
  name   = "pharmacore-alb"
  vpc_id = data.aws_vpc.default.id      # a reference creates a dependency automatically
}

# DATA SOURCE: something that already exists that Terraform only READS (never changes or deletes)
data "aws_vpc" "default" {
  default = true
}

# VARIABLE: an input value (set in terraform.tfvars, -var, or TF_VAR_name)
variable "app_instance_type" {
  type    = string
  default = "t3.micro"
}

# LOCAL: a named expression, to avoid repeating yourself
locals {
  name = "pharmacore"
}

# OUTPUT: a value printed after apply and readable by scripts
output "alb_dns_name" {
  value = aws_lb.main.dns_name
}
```

**Reference syntax:** `<type>.<name>.<attribute>` for resources, `data.<type>.<name>.<attribute>` for data sources, `var.<name>`, `local.<name>`.

## 1.4 The dependency graph
Terraform builds a graph from the references in your code. It creates things in the right order and runs unrelated things in parallel.

```
data.aws_vpc.default ──▶ aws_security_group.alb ──▶ aws_lb.main ──▶ aws_lb_listener.http ──▶ aws_lb_listener_rule.cf
                                                    aws_lb_target_group.api ──┘──────────────────────┘
```
`destroy` walks the same graph backwards. You only need `depends_on` when there's a hidden dependency that no reference shows. That's rare.

## 1.5 State: the most important (and most dangerous) file
- **Where:** not on your PC, but in an **S3 bucket** (the "remote backend"), so the PC and GitHub Actions share it.
- **Locking:** `use_lockfile = true` writes a `.tflock` file in S3, so two `apply`s can't run at once. You don't need a DynamoDB table any more.
- **Versioning:** turned on for the bucket, so a broken state can be rolled back.
- **It contains secrets.** Attribute values are stored in plain text: the ORIGIN_VERIFY header value, and anything marked `sensitive`. The bucket must be **private and encrypted**, and the state must **never be committed**.
- **Never edit it by hand.** Use `terraform state mv / rm`, or `moved {}` and `removed {}` blocks.

## 1.6 Root modules and why this project has two
A **root module** is a folder you run `terraform` in. Each root has **its own state**. A `destroy` can only delete what's in that root's state.

```
infra/base  →  state: base/terraform.tfstate   →  RDS, S3, CloudFront, EC2s, VPC parts, IAM …   (permanent)
infra/lab   →  state: lab/terraform.tfstate    →  ALB, target group, listener, rule            (create/destroy daily)
```
So `terraform -chdir=infra/lab destroy` **physically cannot** delete your database. That's the whole point of the split.

`lab` needs things from `base`, such as subnets, the SG and the app instance. It finds them with **data sources** by name or tag, rather than hard-coded IDs:
```hcl
data "aws_instance" "app" {
  filter {
    name   = "tag:Name"
    values = ["pharmacore-api"]
  }
  filter {
    name   = "instance-state-name"
    values = ["running", "stopped"]
  }
}
```

## 1.7 Import: adopting what you built in the console
Everything already exists, so you **import** it instead of creating it.

```hcl
# imports.tf
import {
  to = aws_ecr_repository.api
  id = "pharmacore-api"          # the "import ID": a different format per resource type
}
```
Then:
```
terraform plan -generate-config-out=generated.tf
```
Terraform reads the real resource and **writes the HCL for you** into `generated.tf`. Move that code into the right file (`ecr.tf`), tidy it up (remove read-only or default attributes, replace hard-coded IDs with references), and run `plan` again until it says:

```
Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.
```
Then `apply`. **This changes nothing in AWS**; it only records the resource in state.

> **Golden rule of importing:** if a plan says **"must be replaced"** or **"destroy"** for something you imported, **stop**. Your code doesn't match reality yet. Fix the code; don't apply.

## 1.8 Lifecycle: safety switches
```hcl
resource "aws_db_instance" "main" {
  # ...
  lifecycle {
    prevent_destroy = true            # any plan that would delete this one fails with an error
    ignore_changes  = [password]      # Terraform never manages or compares this field
  }
}
```
| Setting | Used here for |
|---|---|
| `prevent_destroy` | RDS, the S3 frontend bucket, ECR, CloudFront |
| `ignore_changes` | RDS `password` (kept out of Terraform); EC2 `ami` and `user_data` (so a new AMI doesn't trigger a replacement); CloudFront `origin` (the workflow updates the ALB DNS) |
| `create_before_destroy` | Things that must never be missing during a replacement (rarely needed here) |

## 1.9 Drift
**Drift** is when someone changes AWS in the console and the code no longer matches. The next `plan` shows it as `~ update` and puts things back to what the code says. **After the switch-over, change managed resources only through Terraform.** If you ever have to click in an emergency, copy the change into code the same day.

## 1.10 Built-in functions you will meet
| Function | Example in this project |
|---|---|
| `file()` | `user_data = file("${path.module}/../../deploy/user-data.sh")` |
| `templatefile()` | The NAT user-data script with the VPC CIDR as a variable |
| `jsonencode()` | IAM policies, ECR lifecycle policy |
| `cidrsubnet()` | `cidrsubnet("172.31.0.0/16", 4, 3)` gives `172.31.48.0/20` (private-1b) |
| `toset()` / `for_each` | One resource block for both private subnets |

Try them in `terraform console`.

## 1.11 `count` vs `for_each`
```hcl
resource "aws_subnet" "private" {
  for_each          = { "1a" = "172.31.64.0/20", "1b" = "172.31.48.0/20" }
  vpc_id            = data.aws_vpc.default.id
  availability_zone = "eu-north-1${substr(each.key, 1, 1)}"
  cidr_block        = each.value
  tags              = { Name = "pharmacore-private-${each.key}" }
}
# referenced as aws_subnet.private["1a"].id
```
Prefer `for_each` (keyed by name) over `count` (keyed by position). If you remove an item from the middle of a `count` list, every later index shifts and those resources get recreated.

## 1.12 Modules (later, once everything works)
A module is a folder of `.tf` files with inputs (`variable`) and outputs (`output`) that a root calls:
```hcl
module "alb" {
  source     = "../modules/alb"
  subnet_ids = data.aws_subnets.public.ids
}
```
You don't need modules to start. Add one at the end as an exercise (Phase 9).

---

# Part 2: The complete switch-over plan

## What exists today (all clicked in the console)
| Area | Resources |
|---|---|
| Network | Default VPC + 3 default (public) subnets; **pharmacore-private-1a / 1b**; route table **pharmacore-private-rt** (0.0.0.0/0 → NAT ENI) |
| Compute | **pharmacore-nat** (t4g.nano, public, source/dest check off), **pharmacore-api** (t3.micro, private) |
| Database | **pharmacore-db** (private, DB subnet group **pharmacore-private**) |
| Security groups | pharmacore-alb, pharmacore-ec2, pharmacore-nat, pharmacore-rds |
| Edge | S3 frontend bucket + OAC, CloudFront distribution (origins S3 + `alb-api`), function `spa-rewrite`, response headers policy |
| Images | ECR `pharmacore-api` + lifecycle policy |
| IAM | Roles pharmacore-ec2, pharmacore-nat, pharmacore-gha, pharmacore-scheduler; instance profiles; GitHub OIDC provider |
| Config | SSM `/pharmacore/prod/*`, `/pharmacore/lab/ORIGIN_VERIFY` |
| Ops | EventBridge Scheduler (nightly stop), SNS + CloudWatch alarms/log groups, Budgets |
| On demand | **pharmacore-alb**, target group, listener, rule: created and deleted by hand each session |

## Target layout
```
infra/
├─ README.md
├─ sandbox/            # Phase 1 only: practice, then destroyed
├─ base/               # everything permanent (imported)
│  ├─ versions.tf      # terraform{}, required_providers, backend "s3" { key = "base/terraform.tfstate" }
│  ├─ providers.tf
│  ├─ variables.tf     terraform.tfvars.example (placeholders)   terraform.tfvars (gitignored)
│  ├─ data.tf          # default VPC, default subnets, IGW, account ID
│  ├─ imports.tf
│  ├─ ecr.tf  s3.tf  cloudfront.tf  network.tf  security_groups.tf
│  ├─ ec2.tf  rds.tf  iam.tf  ssm.tf  scheduler.tf  monitoring.tf  budgets.tf
│  └─ outputs.tf
└─ lab/                # the ALB: apply at start, destroy at stop
   ├─ versions.tf  providers.tf   # backend key = "lab/terraform.tfstate"
   ├─ data.tf          # finds subnets, SG, app instance, ORIGIN_VERIFY by name/tag
   ├─ alb.tf
   └─ outputs.tf       # alb_dns_name
```
Add to `.gitignore`:
```
infra/**/.terraform/
*.tfstate
*.tfstate.*
*.tfplan
infra/**/terraform.tfvars
infra/**/generated*.tf
```
**Do** commit `.terraform.lock.hcl` (it pins the provider versions).

## Decisions (and why)
| Decision | Choice | Why |
|---|---|---|
| Terraform version | ≥ 1.11, AWS provider `~> 6.0` | Native S3 state locking |
| Roots | `base` + `lab` (+ `sandbox` for practice) | A `lab` destroy can never reach data |
| Defaults (VPC, default subnets, main route table, IGW) | **Read with `data`**, never imported | Managing AWS defaults is risky and gains nothing |
| Secrets | SecureString SSM values and the RDS password are **not** managed (`ignore_changes`) | Keeps them out of code |
| CloudFront `alb-api` origin DNS | Updated by the existing jq step in `lab-control.yml`; `ignore_changes = [origin]` in base | Two roots never fight over one resource |
| Where it runs | `base` only from your PC. `lab` from your PC, later from GitHub Actions with a narrow role | A public repo shouldn't let CI change IAM, RDS or EC2 |

---

## Phase 0: Prepare (about 30 minutes)
**Do:**
1. Finish cleanup (Part K in [aws-console-private-network.md](aws-console-private-network.md)):
   - terminate the old public EC2;
   - remove its ID from the scheduler and IAM policies;
   - delete the prefix-list rule on `pharmacore-ec2` and the `ec2-api` CloudFront origin;
   - delete `pharmacore-db-old` and the migration snapshot.

   **Anything left over gets imported**, so clean it up first.
2. Install the tools:
   ```powershell
   winget install Hashicorp.Terraform
   terraform -version          # 1.11 or newer
   aws login
   aws sts get-caller-identity # proves your credentials work
   ```
3. Create the **state bucket** by hand (once):
   - S3 → Create bucket → `pharmacore-tfstate-<random-suffix>`, region eu-north-1.
   - Block all public access **on**, versioning **enabled**, default encryption SSE-S3.

**Learn:** why the state bucket can't be created by the Terraform that stores its state in it (the bootstrap problem).

## Phase 1: Fundamentals in a sandbox (about 1–2 hours, practically free)
**Do:** create `infra/sandbox/main.tf` containing one S3 bucket, one variable and one output. Run the full loop:
```
init → fmt → validate → plan → apply → plan (No changes) → change a tag → plan (~) → apply
→ terraform state list / state show → open terraform.tfstate and look → destroy
```
Then add `backend "s3"` and run `terraform init -migrate-state` to move the state into S3. Check that the `sandbox/terraform.tfstate` object exists in the bucket and that a `.tflock` file appears during an apply. Destroy the sandbox at the end.

**Learn:** sections 1.1–1.5 and 1.11 of this guide: providers, resources vs data, variables/locals/outputs, state, plan symbols, the graph, `for_each`, backends, locking.

**Check yourself:**
- Why did `plan` show `~` and not `-/+` when you changed a tag?
- What happens if you delete the bucket in the console and run `plan`?

## Phase 2: First import, ECR (about 30 minutes)
**Do:** in `infra/base`, set up `versions.tf` (backend key `base/terraform.tfstate`) and `providers.tf`, then:
```hcl
import {
  to = aws_ecr_repository.api
  id = "pharmacore-api"
}
import {
  to = aws_ecr_lifecycle_policy.api
  id = "pharmacore-api"
}
```
```
terraform init
terraform plan -generate-config-out=generated.tf
# move the code into ecr.tf, clean it up, delete generated.tf
terraform plan      # → 2 to import, 0 to add, 0 to change, 0 to destroy
terraform apply
terraform plan      # → No changes.
```
Add `lifecycle { prevent_destroy = true }` to the repository.

**Learn:** section 1.7 (import), 1.8 (lifecycle), and why generated code needs cleaning.

## Phase 3: Import the edge, S3 + CloudFront (about 1–2 hours)
| Resource | Type | Import ID |
|---|---|---|
| Frontend bucket | `aws_s3_bucket` | bucket name |
| Bucket policy | `aws_s3_bucket_policy` | bucket name |
| Block public access | `aws_s3_bucket_public_access_block` | bucket name |
| OAC | `aws_cloudfront_origin_access_control` | OAC ID |
| SPA function | `aws_cloudfront_function` | `spa-rewrite` |
| Security headers | `aws_cloudfront_response_headers_policy` | policy ID |
| Distribution | `aws_cloudfront_distribution` | distribution ID |

Then tidy up:
- Replace hard-coded IDs with references. The distribution uses `aws_cloudfront_origin_access_control.main.id`, and the bucket policy uses `aws_cloudfront_distribution.main.arn`.
- Add `ignore_changes = [origin]` and `prevent_destroy` on the distribution and the bucket.

**Learn:** nested blocks (`origin`, `ordered_cache_behavior`), `dynamic` blocks, references vs hard-coded IDs, `jsonencode` for the bucket policy.

## Phase 4: Import network + security groups (about 1–2 hours)
| Resource | Type | Import ID |
|---|---|---|
| Private subnets (2) | `aws_subnet` (with `for_each`) | `subnet-…` |
| Private route table | `aws_route_table` | `rtb-…` |
| Associations (2) | `aws_route_table_association` | `subnet-…/rtb-…` |
| Route to NAT | `aws_route` | `rtb-…_0.0.0.0/0` |
| Security groups (4) | `aws_security_group` | `sg-…` |
| SG rules | `aws_vpc_security_group_ingress_rule` / `_egress_rule` | `sgr-…` |

- Write the route as `network_interface_id = aws_instance.nat.primary_network_interface_id` once the NAT is imported in Phase 5. Until then, use a variable.
- Use separate rule resources, not inline `ingress {}` blocks. They're easier to import, and a change to one rule never touches the others.
- Read the default VPC and default subnets with `data` blocks.

**Learn:** data sources (1.3, 1.6), `for_each` with a map (1.11), `cidrsubnet()` in `terraform console`.

## Phase 5: Import compute + database (about 1–2 hours)
| Resource | Type | Import ID |
|---|---|---|
| NAT EC2 | `aws_instance` | `i-…` |
| App EC2 | `aws_instance` | `i-…` |
| DB subnet group | `aws_db_subnet_group` | `pharmacore-private` |
| RDS | `aws_db_instance` | `pharmacore-db` |

Add the safety settings:
```hcl
resource "aws_instance" "app" {
  # ...
  associate_public_ip_address = false
  user_data                   = file("${path.module}/../../deploy/user-data.sh")
  lifecycle { ignore_changes = [ami, user_data, user_data_replace_on_change] }
}

resource "aws_db_instance" "main" {
  # ...
  publicly_accessible = false
  deletion_protection = true
  skip_final_snapshot = false
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [password]
  }
}
```
**Learn:** which attributes force replacement (subnet, AZ, AMI, engine), `file()` and `templatefile()`, `sensitive`, `terraform plan -refresh-only`.

**Check yourself:** what would happen if you changed the app EC2's `subnet_id` in code?

## Phase 6: Import IAM, SSM, scheduler, monitoring, budgets (about 2 hours)
| Resource | Type | Import ID |
|---|---|---|
| Roles | `aws_iam_role` | role name |
| Inline policies | `aws_iam_role_policy` | `role:policy` |
| Managed policy attachments | `aws_iam_role_policy_attachment` | `role/arn:aws:iam::aws:policy/…` |
| Instance profiles | `aws_iam_instance_profile` | profile name |
| GitHub OIDC provider | `aws_iam_openid_connect_provider` | provider ARN |
| SSM (plain values only) | `aws_ssm_parameter` | `/pharmacore/prod/NAME` |
| Schedules | `aws_scheduler_schedule` | `default/<name>` |
| SNS / alarms / log groups | `aws_sns_topic`, `aws_cloudwatch_metric_alarm`, `aws_cloudwatch_log_group` | ARN / name / name |
| Budgets | `aws_budgets_budget` | `<account-id>:<name>` |

Rewrite the policies as `data "aws_iam_policy_document"` blocks, referencing `aws_instance.app.arn` and the other resources instead of pasted ARNs.

**Then create the first new resource: the `pharmacore-terraform` role** for GitHub Actions.
- **Trust:** the GitHub OIDC provider, for `repo:<owner>/<repo>:environment:lab` only.
- **Permissions:**
  - `elasticloadbalancing:*` on resources named `pharmacore-alb*`, plus `elasticloadbalancing:Describe*`;
  - `ec2:Describe*`;
  - `ssm:GetParameter` on `/pharmacore/lab/ORIGIN_VERIFY` and `kms:Decrypt` (aws/ssm);
  - `s3:GetObject/PutObject/DeleteObject` on `<state-bucket>/lab/*` and `s3:ListBucket` on the bucket.

**Finish line for the import work:** `terraform -chdir=infra/base plan` shows **No changes.** From here on, **no console changes** to anything in `base`.

**Learn:** policy documents, least privilege, `moved {}` for renaming a resource in code without recreating it.

## Phase 7: The ALB in Terraform (`infra/lab`) (about 1–2 hours)
**Do:** write `alb.tf` to match what you click in Part G:
```hcl
resource "aws_lb" "main" {
  name                       = "pharmacore-alb"
  load_balancer_type         = "application"
  internal                   = false
  subnets                    = [data.aws_subnet.public_1a.id, data.aws_subnet.public_1b.id]
  security_groups            = [data.aws_security_group.alb.id]
  idle_timeout               = 130
  xff_header_processing_mode = "preserve"
  drop_invalid_header_fields = true
}

resource "aws_lb_target_group" "api" {
  name                 = "pharmacore-api-tg"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = data.aws_vpc.default.id
  deregistration_delay = 10
  health_check {
    path     = "/healthz"
    interval = 15
  }
}

resource "aws_lb_target_group_attachment" "app" {
  target_group_arn = aws_lb_target_group.api.arn
  target_id        = data.aws_instance.app.id
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "from_cloudfront" {
  listener_arn = aws_lb_listener.http.arn
  priority     = 1
  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [data.aws_ssm_parameter.origin_verify.value]
    }
  }
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}
```
**Test cycle:**
1. Delete any hand-made ALB.
2. Start the lab (RDS, NAT, app).
3. `terraform -chdir=infra/lab apply`, then check that the target is **healthy**.
4. Run **Lab control → start**. Its "Find the ALB" step and jq step point CloudFront at the new DNS name.
5. `https://<cf-domain>/api/settings/status` returns 401, and you can log in.
6. `terraform -chdir=infra/lab destroy`. The ALB is gone from the console.

**Learn:** multiple roots and state isolation (1.6), data sources across roots, `terraform output -raw alb_dns_name`.

## Phase 8: Automate the lab (about 1 hour)
Changes to [lab-control.yml](../.github/workflows/lab-control.yml):

| | start | stop |
|---|---|---|
| New steps | After "Start the app EC2": `hashicorp/setup-terraform`, assume **`pharmacore-terraform`** (`secrets.TF_ROLE_ARN`), `terraform -chdir=infra/lab init -input=false`, `apply -auto-approve -input=false` | First: the same setup, then `terraform -chdir=infra/lab destroy -auto-approve -input=false` |
| Unchanged | Find the ALB → point CloudFront → deploy → smoke test | Stop EC2s + RDS, the "leftover ALB" check (now a safety net) |

Also:
- **New `lab-autodestroy.yml`:** runs on `schedule: cron "0 18 * * *"` (23:30 IST) and runs the `lab` destroy, so a forgotten ALB costs at most one evening.
- **Optional `terraform-check.yml`:** runs on pull requests that touch `infra/**`. It runs `fmt -check` and `validate` for both roots, and `plan` for `lab`.
- **GitHub:** create the Environment **`lab`** and add the secrets `TF_ROLE_ARN` and `TF_STATE_BUCKET`.

**Learn:** Terraform in CI, `-input=false`, OIDC, GitHub Environments.

## Phase 9: Finish and extra study
- Write `infra/README.md`: how to run each root, plus the golden rules below.
- Update [aws-console-private-network.md](aws-console-private-network.md) Part I to say "replaced by Terraform", and update [AWS_ARCHITECTURE.md](AWS_ARCHITECTURE.md).
- **Exercises, once everything works:**
  1. Move the ALB code into a local module `infra/modules/alb` (concepts: modules, inputs and outputs, `moved` blocks).
  2. Add the **S3 gateway endpoint** (free) in `base`: your first resource *created* by Terraform from scratch.
  3. Break something on purpose and recover it. Change an SG rule in the console, then run `plan` and `apply` to see drift fixed.

---

## Cost
| Item | Cost |
|---|---|
| Terraform CLI, GitHub Actions (public repo) | Free |
| State bucket (KBs, versioned) | < $0.05/month |
| Sandbox | Cents, destroyed the same day |
| ALB | Same as now, about $0.03/hour while it exists. The nightly auto-destroy caps a mistake at about 1 day |
| **Total change** | **About $0** |

## Verification checklist
- [ ] After every import phase: `plan` in `base` shows **0 add / 0 change / 0 destroy**, and the app still works through CloudFront.
- [ ] Drift test: change an SG tag in the console. `plan` shows `~`, and `apply` restores it.
- [ ] `prevent_destroy` test: comment out the RDS block. `plan` fails with an error, and nothing is deleted. Put the block back.
- [ ] Lab from the PC: `apply` → healthy target → 401 through CloudFront → `destroy` → no ALB.
- [ ] Lab from Actions: start is green and the app works. Stop removes the ALB, and the summary shows "No ALB found".
- [ ] No IDs in the repo: `git grep -nE "[0-9]{12}|i-0[0-9a-f]{8,}|sg-0[0-9a-f]{8,}|subnet-0[0-9a-f]{8,}"` returns nothing.

## Golden rules
1. **Read every plan.** "must be replaced" or "destroy" on an imported resource means **stop**.
2. After Phase 6, **no console changes** to Terraform-managed resources.
3. **Never commit** state, `terraform.tfvars`, `generated.tf` or `.tfplan` files. The state contains secrets.
4. `base` is applied **only from your PC**. CI touches **only `lab`**.
5. Run the import phases **in order**, and get `No changes` before you start the next one.

## Study order at a glance
| Phase | Main concept | Time |
|---|---|---|
| 0 | Bootstrap, credentials | 30 min |
| 1 | Core loop, state, plan symbols, backends | 1–2 h |
| 2 | Import blocks, generated config | 30 min |
| 3 | Nested/dynamic blocks, references, lifecycle | 1–2 h |
| 4 | Data sources, `for_each`, functions | 1–2 h |
| 5 | Replacement rules, `file()`, sensitive values | 1–2 h |
| 6 | IAM policy documents, least privilege, `moved` | 2 h |
| 7 | Multiple roots, state isolation | 1–2 h |
| 8 | Terraform in CI, OIDC | 1 h |
| 9 | Modules, first new resource, drift practice | open-ended |
