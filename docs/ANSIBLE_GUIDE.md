# Ansible for PharmaCore: how it works and the implementation plan

Read this before you create anything under `ansible/`. Part 1 teaches how Ansible works, using this project's own servers as the examples. Part 2 is the step-by-step plan for moving the server setup and the app deploy from shell scripts to Ansible. Each phase says which concept it teaches.

> **Public repo rule (same as Terraform):** no account IDs, instance IDs or secrets in any committed file. Ansible finds the servers by **tags** and reads secrets from **SSM Parameter Store** on the server itself.

---

# Part 1: How Ansible works

## 1.1 Terraform builds the house, Ansible furnishes it
| | Terraform | Ansible |
|---|---|---|
| Job | **Create** cloud resources: VPC, EC2, RDS, ALB, CloudFront | **Configure the inside** of a server: packages, files, services, containers |
| Talks to | The AWS API | The operating system of each server (here through SSM) |
| Remembers | A **state file** | **Nothing**: it checks the server fresh every run |
| Preview | `terraform plan` | `ansible-playbook ... --check --diff` |
| Language | HCL (`.tf`) | YAML (`.yml`) |
| In this project | `infra/`: creates the NAT and app EC2s | `ansible/`: installs Docker and nginx, sets up NAT forwarding, deploys the API |

**Rule of thumb:** if it shows up in the AWS console, it's Terraform. If you'd need to log in to the server to see it, it's Ansible.

## 1.2 What it replaces in this project
| Today (shell scripts) | Problem | With Ansible |
|---|---|---|
| `deploy/user-data.sh`: Docker, compose, swap | Runs **only once**, at first boot. Changing it does nothing to a running server | Role `docker` + `common`, which can be re-run any time |
| `infra/modules/network/files/nat-user-data.sh` | The same: first boot only | Role `nat` |
| `deploy/ship.sh`: tar → base64 → `ssm send-command` → poll | Hard to read; output only at the end | Ansible copies the files and prints each step |
| `deploy/deploy.sh`: .env, ECR login, compose up, health check | No preview, and always "does everything" | Role `pharmacore_app`: shows **what changed** and supports `--check` |

## 1.3 Agentless: how Ansible reaches the servers
Ansible installs nothing permanent on the servers. Each run, it:
1. connects to the server;
2. copies a small Python script for each task;
3. runs it and reads the JSON result ("ok", "changed" or "failed");
4. deletes the script.

The usual connection is SSH. **Our app EC2 has no public IP and no port 22**, so we use the **SSM connection plugin** (`amazon.aws.aws_ssm`). Older collections call it `community.aws.aws_ssm`. It is the same Session Manager you already use in the console:

```
 GitHub runner / your WSL                        AWS
 ┌──────────────┐   Session Manager (HTTPS)  ┌──────────────┐
 │ ansible      │ ─────────────────────────▶ │ SSM agent on │
 │ + boto3      │                            │ app / NAT EC2│
 │ + SSM plugin │ ──▶ S3 transfer bucket ──▶ │ (downloads   │
 └──────────────┘    (files, 1-day expiry)   │  the files)  │
                                             └──────────────┘
```

**Needs:**
- On the controller: the **Session Manager plugin** for the AWS CLI, plus `boto3` and `botocore`.
- In AWS: a **small S3 bucket** for moving files. The controller needs `ssm:StartSession` and access to that bucket. The EC2s need **no** S3 permission: Ansible hands them presigned download links.
- SSM sessions log in as `ssm-user`, so tasks that need root use **`become: true`** (sudo).

## 1.4 The building blocks
```
ansible/
├─ ansible.cfg              settings (inventory path, roles path, output style)
├─ inventories/dev/         WHICH servers   (inventory + group_vars)
├─ playbooks/site.yml       WHAT to do to which group
└─ roles/docker/            a reusable bundle of tasks (like a Terraform module)
```

| Term | Meaning | Terraform equivalent |
|---|---|---|
| **Controller** | The machine that runs `ansible-playbook` (WSL or a GitHub runner) | where you run `terraform` |
| **Inventory** | The list of servers, in groups | (no direct equivalent) |
| **Module** | One action: `dnf`, `copy`, `service`, `docker_compose_v2` … | a resource type |
| **Task** | One use of a module, with a name | a resource block |
| **Play** | "Run these tasks on this group" | |
| **Playbook** | A YAML file with one or more plays | a root module |
| **Role** | A folder of tasks, files, templates and defaults you can reuse | a module |
| **Handler** | A task that runs **only if notified**, e.g. "restart nginx when its config changed" | |
| **Facts** | Info Ansible gathers about the server: OS, IP, interface names | data sources |
| **Collection** | A package of modules and plugins (`amazon.aws`, `community.docker`) | a provider |

## 1.5 Inventory: which servers
A static inventory lists hosts by hand. We use a **dynamic inventory** instead: it asks AWS for the EC2s on every run, so instance IDs never appear in git and a replaced instance is found automatically.

```yaml
# ansible/inventories/dev/aws_ec2.yml   (the file name must end in aws_ec2.yml)
plugin: amazon.aws.aws_ec2
regions: [eu-north-1]
filters:
  tag:Project: pharmacore
  instance-state-name: running
hostnames: [tag:Name]             # readable names (and no instance IDs in CI logs)
compose:
  ansible_host: instance_id       # ...but SSM connects by instance ID
  ansible_aws_ssm_instance_id: instance_id
keyed_groups:
  - key: ec2_tags.Role            # tag Role=app -> group role_app, Role=nat -> role_nat
    prefix: role
use_deprecated_tags: false        # amazon.aws 12+: tags are in ec2_tags (the old `tags` var is deprecated)
```

Check what it finds:
```bash
ansible-inventory --graph
# @all:
#   |--@role_app:
#   |  |--pharmacore-api-private
#   |--@role_nat:
#   |  |--pharmacore-nat
```

## 1.6 Tasks and modules
A task says **what the end result should be**, not which command to run:
```yaml
- name: Docker is installed
  ansible.builtin.dnf:
    name: docker
    state: present            # "present", not "install": if it's already there, do nothing

- name: Docker is running and starts at boot
  ansible.builtin.systemd_service:
    name: docker
    state: started
    enabled: true
```

Each task reports one of these:
| Result | Meaning |
|---|---|
| `ok` | It was already correct, so nothing was done |
| `changed` | Ansible changed something to make it correct |
| `failed` | Something went wrong; the run stops for that host |
| `skipped` | A `when:` condition was false |

## 1.7 Idempotency: the most important idea
**Idempotent** means you can run it 10 times and get the same result as running it once. After the first run, every later run should show **`changed=0`**.

```
PLAY RECAP
i-0abc...  : ok=18  changed=0  unreachable=0  failed=0  skipped=1
```

Why it matters:
- You can safely re-run a playbook any time, for example after a failure halfway through.
- `changed=0` proves the server matches the code. Anything that shows `changed` means **drift**, like `~` in a Terraform plan.

**Trap:** `ansible.builtin.command` and `shell` always report `changed`, because Ansible can't know what the command did. Prefer a real module. If you must use `command`, add `creates:`, or `changed_when:` with a condition:
```yaml
- name: Create the swap file (only if it does not exist)
  ansible.builtin.command: dd if=/dev/zero of=/swapfile bs=1M count=2048
  args:
    creates: /swapfile
```

## 1.8 Check mode and diff: Ansible's "plan"
```bash
ansible-playbook playbooks/site.yml --check --diff
```
- `--check` means "don't change anything, just tell me what you *would* change".
- `--diff` shows the line-by-line difference for files and templates.
- `--limit role_nat` runs on one group only.

Check mode is **not as exact as `terraform plan`**. Tasks that depend on an earlier task's result can be skipped or wrong in check mode. Treat it as a preview, not a guarantee.

## 1.9 Variables, and where they come from
```yaml
# ansible/roles/pharmacore_app/defaults/main.yml  (role variables start with the role name)
pharmacore_app_dir: /opt/pharmacore
pharmacore_app_ssm_prefix: /pharmacore/prod
pharmacore_app_ecr_repository: pharmacore-api
```
Use them with Jinja2 `{{ }}`:
```yaml
- name: App folder exists
  ansible.builtin.file:
    path: "{{ pharmacore_app_dir }}"
    state: directory
    mode: "0755"
```

Simplified precedence, from **lowest to highest**:
1. role `defaults/main.yml` (sensible defaults, meant to be overridden);
2. `group_vars/all.yml`, then `group_vars/<group>.yml`;
3. `host_vars/<host>.yml`;
4. `vars:` in the playbook;
5. **`-e name=value`** on the command line, which always wins. CI uses it for `-e pharmacore_app_image_tag=$GITHUB_SHA`.

## 1.10 Handlers: act only when something changed
```yaml
# roles/pharmacore_app/tasks/main.yml
- name: nginx config is in place
  ansible.builtin.copy:
    src: nginx-api.conf
    dest: "{{ pharmacore_app_dir }}/nginx-api.conf"
    mode: "0644"
  notify: Restart proxy           # only fires if this task reports "changed"

# roles/pharmacore_app/handlers/main.yml
- name: Restart proxy
  ansible.builtin.command: docker compose -f docker-compose.prod.yml restart proxy
  args:
    chdir: "{{ pharmacore_app_dir }}"
```
Handlers run **once, at the end of the play**, even if several tasks notified them.

## 1.11 Facts, register and when
```yaml
# Facts: gathered automatically at the start of each play
- name: NAT rule on the real default interface (replaces the awk line in nat-user-data.sh)
  ansible.builtin.iptables:
    table: nat
    chain: POSTROUTING
    out_interface: "{{ ansible_default_ipv4.interface }}"
    source: "{{ vpc_cidr }}"
    jump: MASQUERADE

# register: save a task's result; when: run only if a condition holds
- name: Read app settings
  ansible.builtin.slurp:
    src: "{{ pharmacore_app_dir }}/.env"
  register: env_file
  no_log: true

- name: Use the CloudWatch logging override
  ansible.builtin.set_fact:
    compose_files: [docker-compose.prod.yml, docker-compose.cloudwatch.yml]
  when: "'CLOUDWATCH_LOGS=true' in (env_file.content | b64decode)"
```

## 1.12 Secrets: why we do NOT need ansible-vault
`ansible-vault` encrypts secrets so they can be stored in git. We don't store secrets in git at all:
- they live in **SSM Parameter Store** (`/pharmacore/prod/*`), as they do today;
- the **EC2 reads them with its own IAM role**, so they never pass through the GitHub runner;
- tasks that touch them use **`no_log: true`**, so values never appear in the output or the Actions log.

```yaml
- name: Read settings from SSM (on the server, with the server's own role)
  ansible.builtin.command: >
    aws ssm get-parameters-by-path --region {{ aws_region }} --path {{ pharmacore_app_ssm_prefix }}/
    --recursive --with-decryption --query "Parameters[].[Name,Value]" --output text
  register: ssm_params
  changed_when: false             # reading never changes anything
  no_log: true

- name: Write .env (changed only if a setting changed)
  ansible.builtin.copy:
    content: |
      {% for line in ssm_params.stdout_lines %}
      {{ line.split('\t')[0].split('/')[-1] }}={{ line.split('\t')[1] }}
      {% endfor %}
    dest: "{{ pharmacore_app_dir }}/.env"
    mode: "0600"
  no_log: true
```

## 1.13 Roles: reusable bundles
```
roles/pharmacore_app/
├─ defaults/main.yml     default variables (lowest precedence): pharmacore_app_image_tag: latest
├─ tasks/main.yml        the steps, in order
├─ handlers/main.yml     restart proxy
├─ files/                copied as-is: nginx-api.conf, docker-compose.prod.yml ...
└─ templates/            Jinja2 files (*.j2) filled with variables
```
A playbook then simply lists roles:
```yaml
# playbooks/site.yml
- name: NAT instance
  hosts: role_nat
  become: true
  roles: [common, nat]

- name: App instance
  hosts: role_app
  become: true
  roles: [common, docker, pharmacore_app]
```
The NAT play runs first because the app EC2 needs the NAT for internet access (dnf, ECR, Docker Hub).

## 1.14 Collections and pinning versions
Pin versions so a new release doesn't break you overnight, like the Terraform lock file:
```yaml
# ansible/requirements.yml          -> ansible-galaxy collection install -r requirements.yml
collections:
  - name: amazon.aws
    version: ">=12.0.0,<13.0.0"
  - name: community.docker
    version: ">=4.0.0,<6.0.0"
  - name: ansible.posix
    version: ">=2.0.0,<3.0.0"
```
```text
# ansible/requirements.txt          -> pip install -r requirements.txt
ansible-core==<pinned version>
boto3==<pinned version>
botocore==<pinned version>
```

## 1.15 Commands you will use every day
Run these from the `ansible/` folder.

| Command | What it does | Changes servers? |
|---|---|---|
| `ansible-inventory --graph` | Shows which servers were found, in which groups | No |
| `ansible all -m ping` | Tests that Ansible can reach and run Python on every server | No |
| `ansible-playbook playbooks/site.yml --syntax-check` | YAML and structure errors | No |
| `ansible-lint` | Best-practice checks | No |
| `ansible-playbook playbooks/site.yml --check --diff` | Preview ("plan") | No |
| `ansible-playbook playbooks/site.yml` | Configure both servers | **Yes** |
| `ansible-playbook playbooks/site.yml --limit role_nat` | Only the NAT | **Yes** |
| `ansible-playbook playbooks/deploy.yml -e pharmacore_app_image_tag=<sha>` | Deploy one API image | **Yes** |
| `... -v` / `-vvv` | More output, for debugging | |

---

# Part 2: The implementation plan

## Design decisions
| Decision | Choice | Why |
|---|---|---|
| Connection | SSM plugin (`amazon.aws.aws_ssm`) | Private app EC2, no SSH, no keys to manage |
| File transfer | S3 bucket `pharmacore-ansible-<account>`, 1-day expiry | Required by the SSM plugin |
| Inventory | `aws_ec2` plugin, grouped by a new `Role` tag | No IDs in git; survives replacement |
| Secrets | Stay in SSM, read on the server, `no_log` | Never on the runner or in git |
| Controller | WSL2 Ubuntu on the PC; ubuntu-latest in GitHub Actions | Ansible doesn't run natively on Windows |
| Containers | `community.docker.docker_compose_v2` | Idempotent pull/up; "changed" only when a container changed |

## Target layout
```
ansible/
├─ ansible.cfg
├─ requirements.yml / requirements.txt
├─ inventories/dev/
│  ├─ aws_ec2.yml
│  └─ group_vars/  all.yml  role_app.yml  role_nat.yml
├─ playbooks/  site.yml  deploy.yml
└─ roles/
   ├─ common/          swap, base packages, timezone
   ├─ nat/             ip_forward, iptables MASQUERADE, saved rules
   ├─ docker/          docker + compose plugin
   └─ pharmacore_app/  files, .env from SSM, ECR login, compose up, health check
```

## Phase 0: Set up the controller (once, about 30 minutes)
Teaches: what a controller is.
1. Install WSL with `wsl --install -d Ubuntu` (PowerShell as admin), then reboot.
2. In Ubuntu:
   ```bash
   sudo apt update && sudo apt install -y python3-venv unzip
   python3 -m venv ~/ansible-venv && source ~/ansible-venv/bin/activate
   pip install ansible-core boto3 botocore
   ```
3. Install the AWS CLI v2 and the **Session Manager plugin** (Linux 64-bit `.deb` from the AWS docs), then run `aws configure` with the same keys you use on Windows.
4. Your repo is visible at `/mnt/c/Pharma`.

**Gate:** `ansible --version` and `session-manager-plugin` both print a version.

## Phase 1: Terraform prerequisites (about 30 minutes)
Teaches: how the two tools connect (tags and IAM).
- Add the tag `Role = "app"` to the app EC2 and `Role = "nat"` to the NAT, plus `Project = "pharmacore"`.
- Create the S3 transfer bucket: private, encrypted, objects deleted after 1 day.
- The EC2 roles need no change: the SSM plugin gives the instances presigned S3 links.
- Give the GitHub role `ssm:StartSession` / `TerminateSession`, `ec2:DescribeInstances`, and S3 on the bucket.

**Gate:** the `envs/dev/core` plan shows only **adds and in-place changes, 0 to destroy**. After apply, the plan shows No changes.

## Phase 2: Inventory and first connection (about 30 minutes, lab started)
Teaches: dynamic inventory, ad-hoc commands.
- Write `ansible.cfg`, `requirements.yml`, `inventories/dev/aws_ec2.yml` and `group_vars/all.yml`.
- `all.yml` sets the connection:
  ```yaml
  ansible_connection: amazon.aws.aws_ssm
  ansible_aws_ssm_region: eu-north-1
  ansible_aws_ssm_bucket_name: <looked up, not hard-coded>
  ansible_python_interpreter: /usr/bin/python3
  ```

**Gate:** `ansible-inventory --graph` shows one host in `role_app` and one in `role_nat`, and `ansible all -m ping` returns **pong** from both.

## Phase 3: The NAT role (about 1 hour)
Teaches: tasks, modules, facts, handlers, idempotency.
- Roles `common` and `nat`, converted from `nat-user-data.sh`.
- The NAT is already configured, so the first run should change almost nothing. That proves the role describes reality.

**Gate:**
1. `ansible-playbook playbooks/site.yml --limit role_nat --check --diff` shows few or no changes.
2. The real run succeeds.
3. A **second run shows `changed=0`**.
4. The app EC2 can still reach the internet. Test from Session Manager: `curl -I https://pypi.org`.

## Phase 4: The app roles (about 2 hours)
Teaches: roles, files, variables, `no_log`, `block/rescue`.
- `docker`: converted from `deploy/user-data.sh`.
- `pharmacore_app`: converted from `deploy/deploy.sh`. Move `nginx-api.conf` and both compose files into `roles/pharmacore_app/files/`, with their contents unchanged.
- Health check: `ansible.builtin.uri` on `http://127.0.0.1:8000/` with retries. On failure, `rescue` prints the last 50 API log lines.

**Gate:**
1. `--check --diff` passes.
2. The real run succeeds.
3. CloudFront `https://<domain>/api/settings/status` returns **401**.
4. A second run shows `changed=0`.

## Phase 5: Deploy from GitHub Actions (about 1 hour)
Teaches: `-e` variables, running Ansible in CI.
- Add `playbooks/deploy.yml`: only the `pharmacore_app` role, with a new `pharmacore_app_image_tag`.
- In `backend.yml` and `lab-control.yml`, replace `bash deploy/ship.sh ...` with:
  ```yaml
  - uses: actions/setup-python@v5
    with: { python-version: "3.13" }
  - run: pip install -r ansible/requirements.txt && ansible-galaxy collection install -r ansible/requirements.yml
  - run: ansible-playbook playbooks/deploy.yml -e pharmacore_app_image_tag=${{ github.sha }}
    working-directory: ansible
  ```
- Add `ansible/**` to the `backend.yml` path filter.

**Gate:** a backend push deploys green, and Lab control → start deploys green.

## Phase 6: Quality checks in CI (about 30 minutes)
Teaches: linting, like terraform-checks.
- New `.github/workflows/ansible-checks.yml` on PRs that touch `ansible/**`: `yamllint`, `ansible-lint`, and `ansible-playbook --syntax-check`. It needs no AWS access.
- Optional: **Molecule** tests roles inside a Docker container before they ever touch AWS.

## Phase 7: Clean up (about 30 minutes)
- Delete `deploy/ship.sh` and `deploy/deploy.sh`.
- Shrink both user-data scripts to a minimum. That affects only *new* instances, because Terraform ignores `user_data` changes.
- Remove `ssm:SendCommand` from the GitHub role.
- Write `ansible/README.md`: layout, setup, everyday commands.

## Cost
- About $0. The transfer bucket holds a few KB for under a day.
- Session Manager is free.
- Ansible runs only while the lab is up.

## Golden rules
1. **`--check --diff` first, then the real run, then re-run.** The re-run must show `changed=0`.
2. Change servers only through Ansible, never by hand in Session Manager. A manual change is drift, and the next run overwrites it.
3. Prefer real modules over `command`/`shell`. If you must use them, add `creates:` or `changed_when:`.
4. Every task that touches a secret gets `no_log: true`.
5. No IDs, account numbers or secrets in `ansible/`: find servers by tag, and read secrets from SSM.
6. Run `site.yml` on the NAT before the app; the app needs the NAT for internet access.

## Verification checklist
- [ ] `ansible all -m ping` reaches both servers over SSM (no SSH, no public IP)
- [ ] `site.yml` re-run shows `changed=0` on both hosts
- [ ] **Drift test:** delete `/opt/pharmacore/nginx-api.conf` in Session Manager. `site.yml` puts it back and restarts the proxy
- [ ] A backend push deploys the new image; `docker ps` shows the commit SHA tag
- [ ] Lab control → start deploys `latest` and the smoke test passes
- [ ] `git grep -nE "i-0[0-9a-f]{8,}|[0-9]{12}" ansible/` returns nothing
- [ ] No secret values in the Actions logs
