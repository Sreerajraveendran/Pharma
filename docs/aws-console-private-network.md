# Console guide: private app EC2 + public NAT EC2 + ALB

This is the click-by-click version of [AWS_PRIVATE_NETWORK_PLAN.md](AWS_PRIVATE_NETWORK_PLAN.md), done directly in the AWS console without Terraform. Region: **eu-north-1 (Stockholm)**, unless a step says otherwise.

> **Before you start**
> - Start **RDS** and the **current EC2**. The old setup keeps serving traffic until Part H, so you can stop at any point.
> - Push the latest `deploy/nginx-api.conf` (it adds `/healthz` for the ALB health check). Wait for `backend.yml` to deploy it.
> - **Don't run `lab-control start` after Part H** until the workflow is updated (Part J). Its "update CloudFront origin" step expects a public DNS name, and the new EC2 has none.
> - Write down these values as you go: the private subnet ID, the NAT instance ID, the new app instance ID and the ALB DNS name.

---

## Part A: Private subnet

### A1. Check which IP ranges are already used
1. **VPC → Subnets**. Filter by the **default VPC**.
2. Look at the **IPv4 CIDR** column. It's normally `172.31.0.0/20`, `172.31.16.0/20` and `172.31.32.0/20`.
3. Write down the **default subnet in eu-north-1b** (its Subnet ID). The NAT EC2 goes there.

### A2. Create the subnet
1. **VPC → Subnets → Create subnet**
2. **VPC ID:** the default VPC (`172.31.0.0/16`)
3. **Subnet name:** `pharmacore-private-1b`
4. **Availability Zone:** `Europe (Stockholm) / eu-north-1b`
5. **IPv4 subnet CIDR block:** `172.31.48.0/20`. If that range is already in use, take the next free `/20`, such as `172.31.64.0/20`.
6. **Create subnet**

### A3. Turn off auto-assign public IP
1. Select `pharmacore-private-1b` → **Actions → Edit subnet settings**
2. **Enable auto-assign public IPv4 address:** ☐ **unticked**
3. **Save**

---

## Part B: Private route table

1. **VPC → Route tables → Create route table**
   - **Name:** `pharmacore-private-rt`
   - **VPC:** the default VPC
   - **Create route table**
2. Open it → **Subnet associations** tab → **Edit subnet associations**
   - Tick ☑ **`pharmacore-private-1b`** → **Save associations**

> ⚠️ This step is what makes the subnet private. Without it, the new subnet uses the default VPC's **main** route table, which sends `0.0.0.0/0` to the Internet Gateway, so it would be public.

Leave the **Routes** tab alone for now. The NAT route is added in Part E.

---

## Part C: Security groups

### C1. `pharmacore-alb` (new)
1. **EC2 → Security groups → Create security group**
2. **Name:** `pharmacore-alb`. **Description:** `ALB - HTTP from CloudFront only`. **VPC:** the default VPC.
3. **Inbound rules → Add rule**
   - **Type:** HTTP, **Port:** 80
   - **Source:** Custom → type `com.amazonaws.global.cloudfront.origin-facing` → pick the **prefix list** (`pl-…`)
4. **Outbound rules:** leave the default (All traffic, 0.0.0.0/0).
5. **Create security group**

### C2. `pharmacore-nat` (new)
1. **Create security group**. **Name:** `pharmacore-nat`. **Description:** `NAT instance - traffic from app EC2 only`. **VPC:** the default VPC.
2. **Inbound rules → Add rule**
   - **Type:** All traffic
   - **Source:** Custom → `pharmacore-ec2` (the security group)
3. **Outbound:** leave the default.
4. **Create security group**

### C3. `pharmacore-ec2` (edit the existing group)
1. Open `pharmacore-ec2` → **Inbound rules → Edit inbound rules → Add rule**
   - **Type:** HTTP, **Port:** 80, **Source:** Custom → **`pharmacore-alb`**
2. **Keep** the existing CloudFront prefix-list rule for now. The old EC2 still needs it until Part K.
3. **Save rules**

---

## Part D: NAT EC2

### D1. IAM role for the NAT
1. **IAM → Roles → Create role**
2. **Trusted entity type:** AWS service. **Use case:** **EC2** → **Next**
3. Search for and tick ☑ **`AmazonSSMManagedInstanceCore`**. Tick nothing else → **Next**
4. **Role name:** `pharmacore-nat` → **Create role**

### D2. Launch the instance
**EC2 → Instances → Launch instances**

| Field | Value |
|---|---|
| **Name** | `pharmacore-nat` |
| **AMI** | Amazon Linux 2023 AMI. Under it, choose **Architecture: 64-bit (Arm)** |
| **Instance type** | `t4g.nano`. If the Free plan blocks it, use `t4g.micro` |
| **Key pair** | **Proceed without a key pair** |
| **Network settings → Edit** | |
| · VPC | The default VPC |
| · Subnet | The **default subnet in eu-north-1b** (from A1), **not** the private one |
| · Auto-assign public IP | **Enable** |
| · Firewall | **Select existing security group** → `pharmacore-nat` |
| **Storage** | 8 GiB **gp3** |
| **Advanced details** | |
| · IAM instance profile | `pharmacore-nat` |
| · Credit specification | **Standard** |
| · Metadata version | **V2 only (token required)** |
| · User data | Paste the script below |

```bash
#!/bin/bash
set -eux
dnf install -y iptables-services
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-nat.conf
sysctl --system
systemctl enable --now iptables
IFACE=$(ip route show default | awk '{print $5; exit}')
iptables -F FORWARD
iptables -t nat -A POSTROUTING -o "$IFACE" -s 172.31.0.0/16 -j MASQUERADE
iptables-save > /etc/sysconfig/iptables
```

→ **Launch instance**. Write down the **instance ID**.

### D3. Turn off the source/destination check (required)
1. **EC2 → Instances →** select `pharmacore-nat`
2. **Actions → Networking → Change source/destination check**
3. Tick ☑ **Stop** → **Save**

> EC2 normally drops any packet that isn't addressed to the instance itself. A NAT forwards other machines' packets, so this check must be off.

### D4. Check the NAT
1. Wait for **Status check: 2/2 checks passed**.
2. **Connect → Session Manager → Connect**, then run:
   ```bash
   cat /proc/sys/net/ipv4/ip_forward     # → 1
   sudo iptables -t nat -S POSTROUTING   # → -A POSTROUTING -s 172.31.0.0/16 -o ens5 -j MASQUERADE
   ```

---

## Part E: Route the private subnet through the NAT

1. **VPC → Route tables →** `pharmacore-private-rt` → **Routes** tab → **Edit routes → Add route**
   - **Destination:** `0.0.0.0/0`
   - **Target:** **Instance** → choose `pharmacore-nat`. AWS saves it as the NAT's network interface (`eni-…`).
     - Or choose **Network interface** → the `eni-…` ID shown in **EC2 → Instances → pharmacore-nat → Networking tab → Network interfaces**.
2. **Save changes**
3. The routes should now read `172.31.0.0/16 → local` and `0.0.0.0/0 → eni-…` (Active).

---

## Part F: New app EC2 in the private subnet

An existing instance can't change subnets, so you launch a new one with the same settings as before ([aws-console-setup.md](aws-console-setup.md) step 6). Everything deploys from ECR, so nothing is lost.

**EC2 → Launch instances** (the NAT EC2 must be **running**, because user data downloads Docker through it)

| Field | Value |
|---|---|
| **Name** | `pharmacore-api` (or `pharmacore-api-private`) |
| **AMI** | Amazon Linux 2023, **64-bit (x86)** |
| **Instance type** | `t3.micro` |
| **Key pair** | Proceed without a key pair |
| · VPC | The default VPC |
| · Subnet | **`pharmacore-private-1b`** |
| · Auto-assign public IP | **Disable** |
| · Security group | Existing → **`pharmacore-ec2`** |
| **Storage** | 10 GiB gp3 |
| · IAM instance profile | **`pharmacore-ec2`** |
| · Credit specification | Standard |
| · Metadata version | V2 only |
| · User data | The contents of [deploy/user-data.sh](../deploy/user-data.sh) |

→ **Launch instance**. Write down the **new instance ID**.

### F1. Check that outbound through the NAT works
1. After about 3–5 minutes: **Systems Manager → Fleet Manager**. The new instance should show **Ping status: Online**. ✅ That proves the private EC2 can reach SSM through the NAT.
2. **Connect → Session Manager** on the new instance:
   ```bash
   curl -s -o /dev/null -w '%{http_code}\n' https://ecr.eu-north-1.amazonaws.com   # any code, not a timeout
   docker --version && docker compose version
   ```
3. In the EC2 console, the instance's **Public IPv4 address** should be **empty**.

### F2. Deploy the API to the new instance
1. **GitHub → repo → Settings → Secrets and variables → Actions →** edit **`EC2_INSTANCE_ID`** = the new instance ID
2. **Actions → backend → Run workflow** (on `main`). The deploy job sees the instance is running, pushes the image and runs `ship.sh`.
3. Check, in Session Manager on the new instance:
   ```bash
   sudo docker ps                                   # api + proxy are Up
   curl -s 127.0.0.1/healthz                        # ok
   curl -s -o /dev/null -w '%{http_code}\n' 127.0.0.1/api/settings/status   # 200/401/403
   ```

---

## Part G: The ALB

### G1. Target group (create once and keep it; it costs nothing)
1. **EC2 → Target groups → Create target group**
2. **Target type:** Instances
3. **Target group name:** `pharmacore-api-tg`
4. **Protocol / Port:** HTTP / **80**. **IP address type:** IPv4. **VPC:** the default VPC. **Protocol version:** HTTP1
5. **Health checks**
   - **Protocol:** HTTP. **Path:** `/healthz`
   - **Advanced:** Healthy threshold **2**, Unhealthy threshold **2**, Timeout **5**, Interval **15**, Success codes **200**
6. **Next → Register targets:** tick the **new app instance** → port 80 → **Include as pending below** → **Create target group**
7. Open the target group → **Attributes → Edit** → **Deregistration delay:** `10` seconds → **Save**

### G2. Create the secret header value (once)
1. On your PC, in PowerShell: `[guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')`. This prints 64 random characters.
2. **Systems Manager → Parameter Store → Create parameter**
   - **Name:** `/pharmacore/lab/ORIGIN_VERIFY`. Use a path **outside** `/pharmacore/prod/`, so `deploy.sh` doesn't copy it into `.env`.
   - **Type:** SecureString. **Value:** the random string → **Create**
3. You paste this value into the ALB rule (G4) and the CloudFront origin (H1).

### G3. Create the load balancer (repeat this on each study day)
1. **EC2 → Load balancers → Create load balancer → Application Load Balancer → Create**
2. **Name:** `pharmacore-alb`. **Scheme:** **Internet-facing**. **IP address type:** IPv4
3. **Network mapping:** the default VPC. Tick **eu-north-1a** and **eu-north-1b**, each with its **default (public) subnet**. Don't pick the private subnet.
4. **Security groups:** remove `default` and choose **`pharmacore-alb`**
5. **Listeners and routing:** HTTP : 80 → **Default action: Forward to `pharmacore-api-tg`**. G4 changes this to 403.
6. Leave AWS WAF and Global Accelerator **unticked** (they cost extra) → **Create load balancer**
7. Wait for **State: Active** (about 2–4 minutes). Copy the **DNS name** (`pharmacore-alb-…eu-north-1.elb.amazonaws.com`).

### G4. Lock the listener to your CloudFront
1. Load balancer → **Listeners and rules** tab → **HTTP:80** → **Manage rules → Add rule**
   - **Name:** `from-cloudfront` → **Next**
   - **Add condition → HTTP header** → **Header name:** `X-Origin-Verify` → **Value:** your secret string → **Confirm** → **Next**
   - **Action:** Forward to `pharmacore-api-tg` → **Next**
   - **Priority:** `1` → **Next → Create**
2. Back on HTTP:80, open the **Default** rule → **Actions → Edit rule**
   - **Action:** **Return fixed response**. **Response code:** `403`. **Content type:** text/plain. **Body:** `Forbidden` → **Save**

Now any request without the secret header gets a 403, even if it comes from someone else's CloudFront distribution.

### G5. ALB attributes
Load balancer → **Attributes** tab → **Edit**
| Attribute | Value | Why |
|---|---|---|
| **Connection idle timeout** | `130` seconds | PDF generation can take up to 120 s (nginx `proxy_read_timeout`) |
| **X-Forwarded-For header** | **Preserve** | Leaves CloudFront's XFF unchanged, so nginx still sees the visitor's IP for rate limits and the audit log |
| **Drop invalid header fields** | ☑ On | Rejects malformed headers |
| **Deletion protection** | ☐ Off | You must be able to delete it every day |

→ **Save changes**

### G6. Check target health
**Target groups → `pharmacore-api-tg` → Targets** shows the new instance as **healthy** within about 30–60 seconds.
- If it shows **unhealthy**, check the `pharmacore-ec2` inbound rule from `pharmacore-alb` (C3), and that `curl 127.0.0.1/healthz` returns `ok` on the instance (F2).

---

## Part H: Point CloudFront at the ALB

### H1. Add the ALB as an origin
1. **CloudFront → your distribution → Origins → Create origin**
2. **Origin domain:** choose the ALB under **Elastic Load Balancer**, or paste the ALB DNS name
3. **Protocol:** **HTTP only**, HTTP port **80**
4. **Add custom header:** **Header name** `X-Origin-Verify`, **Value** your secret string
5. **Name:** `alb-api`
6. **Additional settings → Response timeout:** `60` seconds
7. **Create origin**

### H2. Switch the `/api/*` behavior
1. **Behaviors** tab → select **`/api/*`** → **Edit**
2. **Origin and origin groups:** **`alb-api`**
3. Leave everything else as it is (CachingDisabled, AllViewerExceptHostHeader, all methods, the security headers policy) → **Save changes**
4. Wait until **Last modified** shows a date instead of **Deploying** (about 3–5 minutes).

### H3. Test
| Test | Expected |
|---|---|
| `https://<dist>.cloudfront.net/` | The app loads |
| `https://<dist>.cloudfront.net/api/settings/status` | 200, 401 or 403 (not 502 or 504) |
| Log in, open an invoice PDF, refresh on a deep link | All work |
| 11 fast wrong logins | The 11th returns **429** |
| Audit log → the login entry's IP | **Your** IP, not 172.31.x.x |
| From your PC: `curl http://<alb-dns>/api/settings/status` | **Times out** (the security group allows only CloudFront) |

**Rollback:** set the `/api/*` behavior's origin back to **`ec2-api`**, start the old EC2, and restore the old `EC2_INSTANCE_ID` secret.

---

## Part I: Daily routine (console version)

The ALB is charged every hour it exists, so **delete it at the end of each session**. The target group, security groups, CloudFront origin and secret all stay; only the ALB itself is recreated.

### Start
1. **RDS** → `pharmacore-db` → **Actions → Start**. Wait until it's **Available**.
2. **EC2** → start **`pharmacore-nat` first**, wait for 2/2 checks, then start **`pharmacore-api`**.
3. **Create the ALB:** repeat **G3, G4 and G5**. That's about 5 minutes of clicks.
4. **CloudFront → Origins → `alb-api` → Edit → Origin domain:** the **new** ALB DNS name → **Save**. It changes on every create.
5. Wait for CloudFront to deploy (about 3–5 minutes) → test `/api/settings/status`.

### Stop
1. **EC2 → Load balancers →** `pharmacore-alb` → **Actions → Delete load balancer** → type `confirm`.
2. **EC2** → stop **`pharmacore-api`** and **`pharmacore-nat`**.
3. **RDS** → stop **`pharmacore-db`**.

> This start routine is exactly what Terraform (`infra/lab`) automates. Once it works by hand, it becomes `terraform apply` and `terraform destroy`.

---

## Part J: Update automation

| Where | Change |
|---|---|
| **EventBridge Scheduler** → the EC2 stop schedule → **Edit** → Target input | `{"InstanceIds": ["<new-app-id>", "<nat-id>"]}` |
| **IAM** → role `pharmacore-scheduler` → its policy | Allow `ec2:StopInstances` on both instance ARNs, or on `instance/*` |
| **IAM** → role `pharmacore-gha` → its policy | Allow `ec2:StartInstances` and `ec2:StopInstances` on both instances, plus `ssm:SendCommand` on the new instance (or on `instance/*`) |
| **GitHub Secrets** | Add `NAT_INSTANCE_ID`. `EC2_INSTANCE_ID` was already changed in F2 |
| **`lab-control.yml`** | Start the NAT before the app EC2; stop both; remove the "update CloudFront origin to EC2 public DNS" step. Until this change is made, use the **Part I** routine instead of `lab-control start` |
| **CloudWatch alarms** | Edit each EC2 alarm (CPU, status check, CPU credits) → change **InstanceId** to the new instance. Optionally add a status-check alarm for `pharmacore-nat` |
| **Budgets** | Optionally add a budget filtered to **Elastic Load Balancing**, $10/month, with Credits unticked. It catches an ALB you forgot to delete |

---

## Part K: Clean up (after a day of successful testing)

1. **EC2 → Instances →** the **old** app EC2 → **Instance state → Terminate**.
2. **Security groups → `pharmacore-ec2` → Inbound rules → Edit** → **delete** the CloudFront prefix-list rule. Only the `pharmacore-alb` rule stays.
3. **CloudFront → Origins →** delete **`ec2-api`**. It's no longer used by any behavior.
4. In **`nginx-api.conf`**, `set_real_ip_from 0.0.0.0/0` can stay. Only the ALB can reach nginx now, and it preserves CloudFront's X-Forwarded-For.

---

## Part L: Move RDS into private subnets

RDS can't move to another subnet group in place, so you **restore a snapshot** into private subnets and then **swap the names**. The endpoint hostname follows the name, so once the new instance is called `pharmacore-db`, nothing else needs to change: `DATABASE_URL`, the GitHub variable, IAM, the scheduler and the alarms all keep working.

```
pharmacore-db (public subnets) ──snapshot──> restore as pharmacore-db-new (private subnets)
rename: pharmacore-db → pharmacore-db-old,  pharmacore-db-new → pharmacore-db
```

> **Before you start**
> - Plan about **45–60 minutes**. The API is down for about 20–30 minutes of that, and the website pages stay up.
> - **Don't start this close to 23:30 IST**, when the nightly schedule stops RDS.
> - Any data written **after the snapshot** is lost, which is why L3 stops the app first.

### L1. Second private subnet (a DB subnet group needs two AZs)
1. **VPC → Subnets → Create subnet**
   - **VPC:** the default VPC
   - **Name:** `pharmacore-private-1a`. **AZ:** `eu-north-1a`. **IPv4 CIDR:** `172.31.64.0/20`. Pick another free `/20` if that's taken.
   - **Create subnet**
2. Select it → **Actions → Edit subnet settings → ☐ Enable auto-assign public IPv4** → **Save**
3. **VPC → Route tables → `pharmacore-private-rt` → Subnet associations → Edit** → tick **both** `pharmacore-private-1b` and **`pharmacore-private-1a`** → **Save associations**

### L2. Private DB subnet group
1. **RDS → Subnet groups** (left menu) → **Create DB subnet group**
2. **Name:** `pharmacore-private`. **Description:** `Private subnets for pharmacore-db`. **VPC:** the default VPC.
3. **Availability Zones:** tick `eu-north-1a` and `eu-north-1b`.
4. **Subnets:** tick **only** `pharmacore-private-1a` (172.31.64.0/20) and `pharmacore-private-1b` (172.31.48.0/20). Check the CIDRs, because the default subnets appear in this list too.
5. **Create**

### L3. Stop writes to the database
1. Make sure **RDS `pharmacore-db` is Available**. Start it if needed.
2. **EC2 → Instances → `pharmacore-api` (private app) → Instance state → Stop.** Stop only this one instance; don't use `lab-control stop`, because that also stops RDS.

### L4. Take a snapshot
1. **RDS → Databases → `pharmacore-db` → Actions → Take snapshot**
2. **Snapshot name:** `pharmacore-db-before-private` → **Take snapshot**
3. **RDS → Snapshots** → wait until **Status: Available** (about 3–10 minutes)

### L5. Restore it into the private subnets
**RDS → Snapshots → tick `pharmacore-db-before-private` → Actions → Restore snapshot**

| Field | Value |
|---|---|
| **DB instance identifier** | `pharmacore-db-new` |
| **Engine version** | Leave the same as the snapshot (PostgreSQL 16.x) |
| **Availability and durability** | **Single-AZ DB instance deployment** |
| **DB instance class** | Burstable → **db.t4g.micro** |
| **Storage** | Leave as in the snapshot (gp2, 20 GiB). **Storage autoscaling: off** |
| **Virtual private cloud (VPC)** | The default VPC |
| **DB subnet group** | **`pharmacore-private`** |
| **Public access** | **No** |
| **VPC security group** | **Choose existing** → **`pharmacore-rds`**. **Remove `default`** |
| **Availability Zone** | **eu-north-1b**, the same AZ as the app EC2, which avoids cross-AZ data charges |
| **Database authentication** | Password authentication |
| **Monitoring / Database Insights** | Standard (free). Turn **off** Enhanced Monitoring and Performance Insights |
| **DB parameter group** | The same one the old instance uses (see **old instance → Configuration → Parameter group**) |
| **Backup retention** | 1 day |
| **Encryption** | Follows the snapshot (leave it) |
| **Log exports** | None |
| **Deletion protection** | Optional |

→ **Restore DB instance**. Wait until **pharmacore-db-new** shows **Available** (about 10–20 minutes).

The master username and password come from the snapshot, so they're the same as before.

### L6. Swap the names
1. **Rename the old one:** **RDS → Databases → `pharmacore-db` → Modify**
   - **DB instance identifier:** `pharmacore-db-old`
   - **Continue → Apply immediately → Modify DB instance**
   - Wait until it's **Available** again (about 1–3 minutes)
2. **Rename the new one:** **`pharmacore-db-new` → Modify**
   - **DB instance identifier:** `pharmacore-db`
   - **Continue → Apply immediately → Modify DB instance**
   - Wait until it's **Available**

### L7. Check the new instance
**RDS → `pharmacore-db` → Connectivity & security**

| Field | Expected |
|---|---|
| **Endpoint** | `pharmacore-db.<same-id>.eu-north-1.rds.amazonaws.com`, exactly the host in `/pharmacore/prod/DATABASE_URL` |
| **Subnet group** | `pharmacore-private` |
| **Subnets** | The two private subnets only |
| **Publicly accessible** | **No** |
| **VPC security groups** | `pharmacore-rds` (active) |

If the endpoint is different, update `/pharmacore/prod/DATABASE_URL` in Parameter Store with the new host.

### L8. Bring the app back
1. **EC2 → `pharmacore-api` → Instance state → Start**
2. **GitHub → Actions → backend → Run workflow**, or use **Lab control → start**. This redeploys and runs the migrations against the new instance.
3. In Session Manager on the app EC2, check the connection:
   ```bash
   getent hosts pharmacore-db.xxxxxxxx.eu-north-1.rds.amazonaws.com   # → 172.31.48.x or 172.31.64.x (a private subnet IP)
   timeout 5 bash -c '</dev/tcp/pharmacore-db.xxxxxxxx.eu-north-1.rds.amazonaws.com/5432' && echo OPEN
   ```
4. In the app: log in, open the inventory and an invoice. The data should be what it was before L3.

### L9. Clean up (after a day of normal use)
1. **RDS → `pharmacore-db-old` → Actions → Delete**
   - ☐ **Create final snapshot**: untick it. You already have `pharmacore-db-before-private`.
   - ☐ **Retain automated backups**: untick it.
   - Tick the acknowledgement → type `delete me` → **Delete**
2. **RDS → Snapshots → `pharmacore-db-before-private`**: keep it for about a week, then delete it. A manual snapshot of a 20 GB database costs about $0.50 a month.
3. Optional: delete the unused **default DB subnet group** if no database uses it.

### Rollback (before L9)
Rename the new instance to `pharmacore-db-new` and the old one back to `pharmacore-db`, then start the old one if it's stopped. The endpoint swaps back with the name.

### Cost of the move
For the hour or two while both instances exist, you pay for two db.t4g.micro instances (about $0.02 an hour extra), plus the snapshot afterwards (about $0.50 a month until you delete it). After L9, the monthly cost is the same as before.

---

## Cost reminder (approximate)

| While studying 3 h/day | Per month |
|---|---|
| ALB (only while it exists) | about $3 |
| NAT EC2 + 8 GB disk + IPv4 | about $1.50 |
| App EC2 public IPv4 removed | −$0.45 |
| **Extra compared with today** | **about $4** (total about $11/month) |

**If you forget to delete the ALB**, it costs about **$0.80 a day**, or about $24 a month.
