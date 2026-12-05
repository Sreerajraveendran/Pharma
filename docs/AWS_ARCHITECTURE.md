# How PharmaCore's AWS services connect

This document maps how the AWS services in this project talk to each other: for a visitor using the site, for a deploy from GitHub, and for the background jobs that start, stop and watch the lab. The diagrams use Mermaid, which GitHub renders automatically.

- **Why the design looks like this:** [AWS_DEPLOYMENT_PLAN.md](AWS_DEPLOYMENT_PLAN.md) (original setup) and [AWS_PRIVATE_NETWORK_PLAN.md](AWS_PRIVATE_NETWORK_PLAN.md) (private network + ALB)
- **How to build it:** [aws-console-setup.md](aws-console-setup.md), then [aws-console-private-network.md](aws-console-private-network.md)

**Region:** everything regional is in `eu-north-1` (Stockholm). CloudFront and IAM are global. CloudFront's metrics and its alarm live in `us-east-1`.

---

## 1. The big picture

```mermaid
flowchart LR
    user([Browser])
    gh([GitHub Actions])

    subgraph global[Global]
        cf[CloudFront distribution<br/>+ spa-rewrite function<br/>+ security headers policy]
        iam[IAM roles<br/>pharmacore-gha / -ec2 / -nat / -scheduler]
    end

    subgraph region[eu-north-1]
        s3[(S3 bucket<br/>pharmacore-web-*)]
        subgraph vpc[Default VPC 172.31.0.0/16]
            subgraph pub[Public subnets]
                alb[ALB pharmacore-alb<br/>created per session]
                nat[NAT EC2 t4g.nano<br/>pharmacore-nat]
            end
            subgraph priv[Private subnet pharmacore-private-1b]
                ec2[App EC2 t3.micro<br/>pharmacore-api, no public IP<br/>nginx + FastAPI in Docker]
            end
            rds[(RDS PostgreSQL 16<br/>pharmacore-db)]
        end
        ecr[(ECR<br/>pharmacore-api images)]
        ssm[Systems Manager<br/>Parameter Store + Run Command]
        cw[CloudWatch<br/>alarms + logs]
        sns[SNS<br/>pharmacore-alerts]
        sched[EventBridge Scheduler<br/>nightly stop]
    end

    user -- HTTPS --> cf
    cf -- "/* (OAC)" --> s3
    cf -- "/api/* HTTP :80<br/>+ X-Origin-Verify header" --> alb
    alb -- "HTTP :80" --> ec2
    ec2 -- "PostgreSQL :5432 (SSL)" --> rds
    ec2 -- "outbound only" --> nat
    nat -- "pull image" --> ecr
    nat -- "SSM agent, settings" --> ssm
    nat -. "logs" .-> cw
    rds -. metrics .-> cw
    cw -- alarm --> sns
    sns -- email --> admin([You])
    gh -- "OIDC login" --> iam
    gh -- "upload, invalidate" --> s3
    gh -- "push image" --> ecr
    gh -- "send deploy command" --> ssm
    ssm -- "run deploy.sh" --> ec2
    sched -- "stop 23:30" --> ec2
    sched -- "stop 23:30" --> nat
    sched -- "stop 23:30" --> rds
```

| Service | Role in the project |
|---|---|
| **CloudFront** | The only public address (`https://d....cloudfront.net`). Splits traffic by path, adds HTTPS and the security headers, and sends the secret `X-Origin-Verify` header to the ALB |
| **S3** | Stores the built React app. Private; only CloudFront can read it |
| **ALB** | The public entry point for `/api/*`. It forwards only requests that carry the secret header and returns 403 for everything else. **Created at the start of a study session and deleted at the end**, because it's billed every hour it exists |
| **App EC2** | Runs the API: nginx (rate limits, real client IP, `/healthz`) in front of FastAPI, both in Docker. It sits in a **private subnet with no public IP** |
| **NAT EC2** | A small public instance that gives the private app EC2 **outbound** internet access (ECR, SSM, CloudWatch, OS updates). It accepts no connections from the internet |
| **RDS** | The PostgreSQL database. Not publicly accessible; only the app EC2 can reach it |
| **ECR** | Stores the API's Docker images |
| **Systems Manager** | Parameter Store holds the app's settings and secrets. Run Command lets GitHub deploy without SSH. Session Manager gives you a browser shell on both EC2s |
| **IAM** | Four roles that let GitHub, the two EC2s and the scheduler do only their own jobs |
| **EventBridge Scheduler** | Stops both EC2s and RDS every night, in case you forget. It can't delete the ALB |
| **CloudWatch + SNS** | Watches the metrics, raises alarms, and emails you |

---

## 2. A visitor uses the site

### 2a. Loading a page
```mermaid
sequenceDiagram
    autonumber
    participant B as Browser
    participant CF as CloudFront (edge near the user)
    participant FN as spa-rewrite function
    participant S3 as S3 bucket

    B->>CF: GET https://d....cloudfront.net/billing
    CF->>FN: viewer request
    FN-->>CF: no dot in last segment, so rewrite to /index.html
    alt cached at this edge
        CF-->>B: index.html from cache
    else not cached
        CF->>S3: GET /index.html (signed by OAC)
        S3-->>CF: index.html (Cache-Control: no-cache)
        CF-->>B: index.html + security headers
    end
    B->>CF: GET /assets/index-abc123.js
    CF->>S3: (only on a cache miss)
    CF-->>B: JS file (cached for a year, the name has a hash)
```

- **The rewrite:** paths without a dot (`/billing`, `/inventory/42`) become `/index.html`, and React then shows the right page. Files like `/assets/x.js` pass through unchanged.
- **The security headers** (CSP, HSTS, X-Frame-Options and others) are added by CloudFront's response headers policy on every response.
- **S3 only answers CloudFront.** The bucket policy allows `s3:GetObject` only for this distribution, checked through Origin Access Control (OAC).
- **Pages load even when the lab is stopped.** Only `/api/*` needs the ALB, EC2 and RDS.

### 2b. Logging in and calling the API
```mermaid
sequenceDiagram
    autonumber
    participant B as Browser
    participant CF as CloudFront
    participant ALB as ALB (public subnets)
    participant NG as nginx (app EC2, port 80)
    participant API as FastAPI (app EC2, port 8000)
    participant DB as RDS PostgreSQL

    B->>CF: POST /api/auth/login (HTTPS)
    Note over CF: /api/* behavior: no caching,<br/>forwards cookies, headers, query strings<br/>adds X-Forwarded-For (client IP) + X-Origin-Verify
    CF->>ALB: POST /api/auth/login (HTTP, from a CloudFront IP)
    Note over ALB: rule 1: X-Origin-Verify matches, so forward<br/>default: 403 Forbidden<br/>X-Forwarded-For mode: preserve
    ALB->>NG: forward to target group pharmacore-api-tg
    Note over NG: real client IP = last X-Forwarded-For entry<br/>rate limit: 10 logins/min per IP
    NG->>API: proxy to api:8000 (Docker network)
    API->>DB: check user and password (SSL)
    DB-->>API: user row
    API->>DB: store session
    API-->>NG: 200 + Secure session cookie (path /api)
    NG-->>ALB: response
    ALB-->>CF: response
    CF-->>B: response + security headers
    B->>CF: GET /api/... with cookie + X-CSRF-Token
    CF->>ALB: forwarded (with the secret header)
    ALB->>NG: forwarded
    NG->>API: forwarded
    API->>DB: validate session, run query
    API-->>B: JSON (back through nginx, the ALB and CloudFront)
```

- The browser only ever talks to **one address**, so the session cookie and CSRF token work without any cross-site setup.
- **Only your distribution can use the ALB.** Its security group allows only CloudFront IPs, and its listener forwards only requests with the correct `X-Origin-Verify` value. Another AWS customer's CloudFront distribution pointed at your ALB gets a 403.
- **The visitor's real IP survives two hops.** CloudFront appends it to `X-Forwarded-For`, and the ALB is set to **preserve** that header instead of adding its own entry, so nginx's last-entry rule still finds the visitor.
- **Timeouts:** CloudFront waits up to 60 s for the origin, the ALB keeps idle connections for 130 s, and nginx waits up to 120 s for FastAPI. That leaves room for slow PDF generation.
- **Encryption:** browser → CloudFront and app EC2 → RDS are encrypted. CloudFront → ALB → EC2 is plain HTTP.
- Sessions are stored **in PostgreSQL**, not in the server's memory.

---

## 3. Network: who can reach whom

### 3a. Subnets and routes
```mermaid
flowchart TB
    igw[Internet Gateway]
    subgraph vpc[Default VPC 172.31.0.0/16]
        subgraph pub1a[Public default subnet, eu-north-1a]
            alb1[ALB node]
        end
        subgraph pub1b[Public default subnet, eu-north-1b]
            alb2[ALB node]
            nat[NAT EC2<br/>public IP<br/>source/dest check OFF]
        end
        subgraph priv1b[Private subnet 172.31.48.0/20, eu-north-1b]
            ec2[App EC2<br/>no public IP]
        end
        rds[(RDS<br/>default DB subnet group<br/>not publicly accessible)]
    end

    ec2 -- "0.0.0.0/0 via pharmacore-private-rt" --> nat
    nat -- "0.0.0.0/0 via main route table" --> igw
    alb1 --> ec2
    alb2 --> ec2
    ec2 -- "172.31.0.0/16 local" --> rds
```

| Route table | Subnets | `0.0.0.0/0` goes to | Makes the subnet |
|---|---|---|---|
| Main route table of the default VPC | The three default subnets (1a, 1b, 1c) | Internet Gateway | **Public** |
| `pharmacore-private-rt` (explicitly associated) | `pharmacore-private-1b` | The NAT EC2's network interface | **Private** |

- **Inbound user traffic never uses the NAT.** It arrives through the ALB.
- **App EC2 → RDS stays inside the VPC** through the `local` route. The NAT isn't involved.
- **The NAT rewrites the source address** (iptables MASQUERADE), so AWS services see the NAT's public IP. Replies come back through it. Nobody on the internet can open a connection to the app EC2.
- **RDS is still in the default DB subnet group** (public subnets), but it has no public IP, and only `pharmacore-ec2` may connect. Moving it into private subnets is optional (plan, step 9).

### 3b. Security groups
```mermaid
flowchart LR
    internet([Internet])
    cfpl[CloudFront<br/>origin-facing IPs]
    subgraph vpc[Default VPC]
        subgraph sgalb[SG pharmacore-alb]
            alb[ALB]
        end
        subgraph sgec2[SG pharmacore-ec2]
            ec2[App EC2]
        end
        subgraph sgnat[SG pharmacore-nat]
            nat[NAT EC2]
        end
        subgraph sgrds[SG pharmacore-rds]
            rds[(RDS)]
        end
    end

    internet -. "blocked" .-> alb
    internet -. "blocked" .-> nat
    internet -. "no route" .-> ec2
    internet -. "blocked" .-> rds
    cfpl -- "TCP 80" --> alb
    alb -- "TCP 80" --> ec2
    ec2 -- "all traffic (outbound)" --> nat
    ec2 -- "TCP 5432" --> rds
    nat -- "outbound 443/80" --> internet
```

| From | To | Port | Allowed by |
|---|---|---|---|
| Browser | CloudFront | 443 | Public, HTTPS |
| CloudFront | ALB | 80 | `pharmacore-alb` inbound: prefix list `com.amazonaws.global.cloudfront.origin-facing`, **plus** the listener rule that checks `X-Origin-Verify` |
| ALB | App EC2 | 80 | `pharmacore-ec2` inbound: source is the `pharmacore-alb` security group |
| App EC2 | NAT EC2 | any | `pharmacore-nat` inbound: source is the `pharmacore-ec2` security group |
| App EC2 | RDS | 5432 | `pharmacore-rds` inbound: source is the `pharmacore-ec2` security group |
| NAT EC2 | Internet (ECR, SSM, CloudWatch, dnf) | 443/80 | Default outbound rule |
| Anyone else | ALB, NAT, app EC2 or RDS | any | Nothing allows it, so it's blocked |

- **No SSH anywhere.** Port 22 isn't open on any instance. Shells and deploys go through Systems Manager.
- **No Elastic IPs.** The NAT's auto-assigned public IP changes on each start, which doesn't matter because it only makes outbound connections. CloudFront finds the ALB by DNS name.
- **No NAT Gateway.** The NAT EC2 does the same job for about $1 a month and can be stopped.

---

## 4. Identity: which role does what

```mermaid
flowchart TB
    subgraph who[Who acts]
        gh([GitHub Actions<br/>main branch only])
        ec2([App EC2])
        nat([NAT EC2])
        sch([EventBridge Scheduler])
    end
    subgraph roles[IAM roles]
        rgha[pharmacore-gha]
        rec2[pharmacore-ec2]
        rnat[pharmacore-nat]
        rsch[pharmacore-scheduler]
    end
    gh -- "OIDC token, AssumeRoleWithWebIdentity" --> rgha
    ec2 -- "instance profile" --> rec2
    nat -- "instance profile" --> rnat
    sch -- "AssumeRole" --> rsch

    rgha --> p1["S3: put, delete, list on the bucket<br/>CloudFront: invalidate, read and update config<br/>ECR: push to pharmacore-api<br/>EC2: describe; start and stop the app + NAT EC2s<br/>ELB: describe load balancers<br/>RDS: describe, start, stop<br/>SSM: send command to the app EC2, read result"]
    rec2 --> p2["SSM: Session Manager agent<br/>SSM: read /pharmacore/prod/*<br/>KMS: decrypt through SSM<br/>ECR: pull images<br/>CloudWatch Logs: write to /pharmacore/*"]
    rnat --> p3["SSM: Session Manager agent only"]
    rsch --> p4["EC2: stop the app + NAT EC2s<br/>RDS: stop pharmacore-db"]
```

| Role | Trusted by | How it logs in | No stored keys because… |
|---|---|---|---|
| `pharmacore-gha` | Only `repo:Sreerajraveendran@<owner-id>/Pharma@<repo-id>:ref:refs/heads/main` | GitHub OIDC token, exchanged for temporary credentials | Tokens are short-lived and issued per workflow run |
| `pharmacore-ec2` | `ec2.amazonaws.com` | Instance profile on the app EC2, read from instance metadata (IMDSv2 only) | AWS rotates the credentials automatically |
| `pharmacore-nat` | `ec2.amazonaws.com` | Instance profile on the NAT EC2 (IMDSv2 only) | AWS rotates the credentials automatically |
| `pharmacore-scheduler` | `scheduler.amazonaws.com` | EventBridge assumes it at 23:30 | Used only by AWS |

- **Secrets:** the database URL and the first admin password are SSM **SecureString** parameters, encrypted with the AWS-managed KMS key `alias/aws/ssm`. Only `pharmacore-ec2` can read and decrypt them. They never pass through GitHub.
- **The NAT box holds nothing valuable.** Its role has Session Manager access only: no secrets, no ECR and no database access. If it were compromised, the attacker would gain very little.
- **`pharmacore-gha` can run commands only on the app EC2**, not on the NAT. It can only start and stop the NAT.

---

## 5. Deploying from GitHub

### 5a. Frontend (changes under `frontend/`)
```mermaid
sequenceDiagram
    autonumber
    participant GH as GitHub Actions
    participant STS as AWS STS
    participant S3 as S3 bucket
    participant CF as CloudFront

    GH->>GH: build job: npm ci, npm run build
    Note over GH: deploy job runs only on main
    GH->>STS: OIDC token for repo + main
    STS-->>GH: temporary credentials (pharmacore-gha)
    GH->>S3: sync dist/assets (Cache-Control: immutable, 1 year)
    GH->>S3: sync index.html etc. (Cache-Control: no-cache, --delete)
    GH->>CF: create invalidation for / and /index.html
    CF-->>GH: invalidation ID
```

EC2, the ALB and RDS aren't involved, so frontend deploys work even while the lab is stopped.

### 5b. Backend (changes under `backend/` or `deploy/`)
```mermaid
sequenceDiagram
    autonumber
    participant GH as GitHub Actions
    participant ECR as ECR
    participant EC2API as EC2 API
    participant SSM as Systems Manager
    participant VM as App EC2 (private)
    participant NAT as NAT EC2
    participant PS as Parameter Store
    participant DB as RDS

    GH->>GH: test job: pytest against a temporary Postgres
    GH->>ECR: docker push :<sha> and :latest
    GH->>EC2API: describe-instances (is the app EC2 running?)
    alt stopped
        EC2API-->>GH: stopped
        Note over GH: skip; the next lab start deploys :latest
    else running
        GH->>SSM: send-command (deploy files + deploy.sh <sha>)
        Note over VM,NAT: the SSM agent polls SSM through the NAT
        SSM->>VM: run on the instance
        VM->>NAT: (all outbound traffic)
        NAT->>PS: get-parameters-by-path /pharmacore/prod/
        PS-->>VM: settings + decrypted secrets, written to .env
        NAT->>ECR: docker login + pull image
        VM->>VM: docker compose up -d
        VM->>DB: alembic upgrade head (on container start, inside the VPC)
        VM->>VM: wait until GET 127.0.0.1:8000/ answers
        GH->>SSM: poll get-command-invocation
        SSM-->>GH: Success + output
    end
```

- **GitHub never connects to the server.** It leaves a command with SSM, and the agent on the private EC2 collects it through the NAT. That's why the deploy targets the **instance ID**: the private EC2 has no public address.
- **The NAT must be running for a deploy.** Without it, the SSM agent is offline and the image can't be pulled.

### 5c. Lab control: start and stop
```mermaid
sequenceDiagram
    autonumber
    actor You
    participant GH as Lab control (GitHub)
    participant DB as RDS
    participant NAT as NAT EC2
    participant VM as App EC2
    participant ALB as ALB
    participant CF as CloudFront
    participant SSM as Systems Manager

    Note over You,ALB: before start: create the ALB in the console<br/>(listener rule + default 403 + attributes)
    Note over GH: action = start
    GH->>DB: start-db-instance, wait until available (5-10 min)
    GH->>NAT: start-instances, wait for status checks
    GH->>VM: start-instances, wait for status checks
    GH->>ALB: describe-load-balancers pharmacore-alb
    alt ALB exists
        ALB-->>GH: DNS name (new on every create)
        GH->>CF: update the alb-api origin to the ALB DNS name
        GH->>CF: wait until deployed
        GH->>SSM: deploy :latest (same as 5b)
        GH->>CF: GET /api/settings/status, expect 200/401/403
        Note over GH: summary shows the app URL
    else no ALB
        GH->>SSM: deploy :latest (same as 5b)
        Note over GH: warning: create the ALB, then run start again
    end

    Note over GH: action = stop
    GH->>VM: stop-instances
    GH->>NAT: stop-instances
    GH->>DB: stop-db-instance
    GH->>ALB: describe-load-balancers
    Note over GH: warning if the ALB still exists
    Note over You,ALB: after stop: delete the ALB in the console
```

- **Start order matters:** the NAT starts before the app EC2, because the app needs it to reach SSM and ECR.
- **The ALB's DNS name changes every time it's recreated**, so `start` updates the CloudFront origin `alb-api` (GitHub variable `CF_API_ORIGIN_ID`).
- **The ALB is created and deleted by hand** for now. Terraform will replace those two manual steps.
- `backend` and `lab-control` share a lock (`pharmacore-aws`), so a deploy never runs during a start or stop.

---

## 6. Background jobs and monitoring

```mermaid
flowchart LR
    subgraph nightly[Every night, 23:30]
        sch[EventBridge Scheduler]
    end
    sch -- "ec2:StopInstances" --> ec2[App EC2]
    sch -- "ec2:StopInstances" --> nat[NAT EC2]
    sch -- "rds:StopDBInstance" --> rds[(RDS)]

    ec2 -- "CPUUtilization, CPUCreditBalance,<br/>StatusCheckFailed" --> cw[CloudWatch metrics<br/>eu-north-1]
    nat -- "StatusCheckFailed" --> cw
    rds -- "CPUUtilization, FreeStorageSpace,<br/>FreeableMemory" --> cw
    ec2 -- "container logs (when CLOUDWATCH_LOGS=true)" --> logs[CloudWatch Logs<br/>/pharmacore/api, /pharmacore/proxy]
    cw --> alarms[Alarms]
    alarms -- "In alarm" --> sns[SNS pharmacore-alerts]
    cf[CloudFront] -- 5xxErrorRate --> cwg[CloudWatch<br/>us-east-1]
    cwg --> alarmg[pharmacore-cloudfront-5xx]
    alarmg --> snsg[SNS pharmacore-alerts-global]
    budget[AWS Budgets<br/>pharmacore-alb-guard] -- "ELB spend over $5" --> mail
    sns --> mail([Your email])
    snsg --> mail
```

| Job | Trigger | What happens |
|---|---|---|
| Nightly stop | EventBridge Scheduler, 23:30 local time | Stops both EC2s and RDS. Harmless if they're already stopped. Also catches RDS restarting itself after 7 days |
| Forgotten-ALB guard | `lab-control stop` warning + the AWS Budgets alert on Elastic Load Balancing | The scheduler **can't** delete the ALB, so these remind you instead |
| Alarms | CloudWatch, every 1–5 minutes | Missing data counts as OK, so a stopped lab doesn't alarm. An alarm sends one email through SNS |
| ALB health check | ALB, every 15 s while the ALB exists | `GET /healthz` on the app EC2. nginx answers it itself, without calling FastAPI |
| Central logs | Docker's `awslogs` driver, through the NAT | Only when `/pharmacore/prod/CLOUDWATCH_LOGS` is `true`. Kept for 1 week |
| Session cleanup | Inside the API, hourly | Deletes expired sessions from PostgreSQL |

---

## 7. Where each setting lives

| Value | Stored in | Used by |
|---|---|---|
| Database URL, admin password | SSM Parameter Store, SecureString, `/pharmacore/prod/*` | App EC2 (`deploy.sh` writes `.env`) |
| Other app settings (`ENVIRONMENT`, `COOKIE_SECURE`, …) | SSM Parameter Store, String, `/pharmacore/prod/*` | App EC2 |
| CloudFront ↔ ALB secret header value | SSM Parameter Store, SecureString, `/pharmacore/lab/ORIGIN_VERIFY` | You, when creating the ALB rule. Kept outside `/prod/` so the app never receives it |
| `AWS_ROLE_ARN`, `S3_BUCKET`, `CF_DISTRIBUTION_ID`, `EC2_INSTANCE_ID` (app), `NAT_INSTANCE_ID` | GitHub Actions **secrets** | Workflows (masked in logs) |
| `AWS_REGION`, `ECR_REPOSITORY`, `CF_API_ORIGIN_ID` (= `alb-api`), `RDS_INSTANCE_ID` | GitHub Actions **variables** | Workflows |
| API image | ECR, tags `:<commit sha>` and `:latest`, last 3 kept | App EC2 |
| Built frontend | S3 bucket | CloudFront |
| Server files (compose, nginx config, `deploy.sh`) | This repo, `deploy/` | Sent to `/opt/pharmacore` on every deploy |
| NAT forwarding rules | User data on the NAT EC2, saved in `/etc/sysconfig/iptables` | NAT EC2, on every boot |

---

## 8. Daily routine

| Start studying | Finish studying |
|---|---|
| 1. Create the ALB in the console ([guide](aws-console-private-network.md), G3–G5) | 1. **Actions → Lab control → stop** |
| 2. **Actions → Lab control → start** (about 10–15 min) | 2. **Delete the ALB** (EC2 → Load balancers → Actions → Delete) |
| 3. Open the app URL from the run summary | |

---

## 9. Known gaps

| Gap | Effect | Planned fix |
|---|---|---|
| The ALB is created and deleted by hand | Several minutes of clicks per session; a forgotten ALB costs about $0.80/day | Terraform `infra/lab` with `apply`/`destroy`, plus a nightly auto-destroy workflow |
| The NAT EC2 is a single point of failure | If it's down, deploys fail and the app can't reach AWS services | Start it first (lab-control does); a NAT Gateway would remove this but costs about $35/month |
| CloudFront → ALB → EC2 is HTTP | Those legs aren't encrypted | An HTTPS listener with an ACM certificate (needs a domain), or CloudFront VPC Origins |
| Single app EC2, single-AZ RDS | A failure or a deploy causes downtime | An Auto Scaling group behind the ALB + Multi-AZ RDS (not worth the cost for study) |
| RDS still in the default (public) subnets | No practical exposure (no public IP), but not fully private | Second private subnet + snapshot restore into a private DB subnet group |
| 1-day RDS backups only | Limited recovery | Nightly `pg_dump` to S3 |
| Old public EC2, `ec2-api` origin and the CloudFront prefix-list rule on `pharmacore-ec2` still exist | Unused leftovers | Cleanup, Part K of the console guide |
| Built by hand in the console | Hard to rebuild or review | Terraform ([plan](AWS_PRIVATE_NETWORK_PLAN.md)) |
