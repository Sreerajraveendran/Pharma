# infra/

Terraform for the PharmaCore AWS lab. Concepts and history: [docs/TERRAFORM_GUIDE.md](../docs/TERRAFORM_GUIDE.md).

## Layout
```
infra/
├─ bootstrap/          State bucket for every other stack. Local state, run once per account.
├─ modules/            Reusable building blocks: no backend, no provider, no hard-coded names.
│  ├─ security/        4 security groups + rules (who may talk to whom)
│  ├─ network/         private subnets, route table, NAT instance (+ its IAM role)
│  ├─ app-server/      private app EC2 (+ its IAM role and policies)
│  ├─ database/        RDS PostgreSQL + subnet group
│  ├─ registry/        ECR repository + lifecycle policy
│  ├─ edge/            S3 frontend bucket + CloudFront (function, headers policy, OAC)
│  ├─ github-oidc/     GitHub Actions OIDC provider + deploy role
│  ├─ operations/      app settings (SSM), nightly stop, logs, alarms, budget
│  └─ alb/             load balancer in front of the app EC2
├─ envs/               One folder per environment; each folder = one state.
│  └─ dev/
│     ├─ core/         permanent layer: calls every module except alb   (state: dev/core)
│     └─ alb/          on-demand layer: apply to study, destroy after   (state: dev/alb)
└─ examples/           Practice code, not part of any environment.
```

**Why `core` and `alb` are separate states:** `terraform destroy` in `envs/dev/alb` can only ever delete the ALB. RDS, S3 and CloudFront live in `core`'s state, out of its reach.

**Adding an environment (e.g. prod):** copy `envs/dev/` to `envs/prod/`, change the state keys to `prod/...`, the `name` local and the sizes (`multi_az = true`, `deletion_protection = true`, bigger instances), ideally in a separate AWS account. The modules stay the same.

## First-time setup on a PC
```powershell
cd infra/envs/dev/core
copy backend.hcl.example backend.hcl            # set the state bucket name
copy terraform.tfvars.example terraform.tfvars  # set real values
terraform init -backend-config="backend.hcl"

cd ../alb
copy backend.hcl.example backend.hcl
terraform init -backend-config="backend.hcl"
```

## Everyday commands
| Task | Command |
|---|---|
| Check the permanent layer | `terraform -chdir=infra/envs/dev/core plan` |
| Create the ALB (app EC2 must be running) | `terraform -chdir=infra/envs/dev/alb apply` |
| Remove the ALB | `terraform -chdir=infra/envs/dev/alb destroy` |
| Format everything | `terraform fmt -recursive infra` |

## Golden rules
1. Read every plan. **"must be replaced" or "destroy" on core resources means stop.**
2. Change infrastructure only in code, never in the console.
3. Never commit state, `terraform.tfvars`, `backend.hcl` or `generated*` files (all gitignored).
4. Moving a resource between files or modules needs a `moved` block, or Terraform destroys and recreates it.
