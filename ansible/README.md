# ansible/

Configures what runs **inside** the two lab EC2s; Terraform (`infra/`) creates them. Concepts and plan: [docs/ANSIBLE_GUIDE.md](../docs/ANSIBLE_GUIDE.md).

## Layout
```
ansible/
├─ ansible.cfg                  settings (inventory path, roles path, python3 on the servers)
├─ requirements.txt             controller: ansible-core, boto3   (pip)
├─ requirements-dev.txt         + ansible-lint, yamllint          (pip)
├─ requirements.yml             collections: amazon.aws, community.docker, ansible.posix (ansible-galaxy)
├─ inventories/dev/
│  ├─ aws_ec2.yml               finds running instances tagged Project=pharmacore; groups by tag Role
│  └─ group_vars/               all.yml (SSM connection), role_app.yml, role_nat.yml
├─ playbooks/
│  ├─ site.yml                  full setup: NAT first, then the app
│  └─ deploy.yml                deploy one API image (CI and lab-control)
└─ roles/
   ├─ common/                   journald size, swap (app only)
   ├─ nat/                      ip_forward + iptables MASQUERADE        (was nat-user-data.sh)
   ├─ docker/                   Docker + compose plugin                 (was deploy/user-data.sh)
   └─ pharmacore_app/           .env from SSM, ECR login, compose up, health check (replaced deploy/ship.sh + deploy.sh)
```

How it connects: **Session Manager**, not SSH. Files travel through the S3 bucket `pharmacore-ansible-<account>` (Terraform output `ansible_bucket`), and objects expire after 1 day. Secrets stay in SSM Parameter Store. The app EC2 reads them with its own role, and every task that touches them has `no_log`.

## First-time setup (WSL Ubuntu)
```bash
sudo apt update && sudo apt install -y python3-venv curl unzip
python3 -m venv ~/ansible-venv
source ~/ansible-venv/bin/activate
pip install -r /mnt/c/Pharma/ansible/requirements-dev.txt
ansible-galaxy collection install -r /mnt/c/Pharma/ansible/requirements.yml

# AWS CLI v2 + Session Manager plugin (Linux x86_64)
curl -fsSL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp && sudo /tmp/aws/install
curl -fsSL https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb -o /tmp/smp.deb
sudo dpkg -i /tmp/smp.deb
aws configure            # same keys as on Windows, region eu-north-1

# /mnt/c is world-writable, so Ansible ignores ansible.cfg in the current folder: name it explicitly
echo 'export ANSIBLE_CONFIG=/mnt/c/Pharma/ansible/ansible.cfg' >> ~/.bashrc
```

## Everyday commands
Activate the venv first (`source ~/ansible-venv/bin/activate`), then run these from `/mnt/c/Pharma/ansible`. The lab must be started.

| Task | Command |
|---|---|
| Which servers were found | `ansible-inventory --graph` |
| Can Ansible reach them | `ansible all -m ansible.builtin.ping` |
| Preview ("plan") | `ansible-playbook playbooks/site.yml --check --diff` |
| Configure everything | `ansible-playbook playbooks/site.yml` |
| Only the NAT | `ansible-playbook playbooks/site.yml --limit role_nat` |
| Deploy an image | `ansible-playbook playbooks/deploy.yml -e pharmacore_app_image_tag=<git sha>` |
| Lint | `yamllint . && ansible-lint` |

## Golden rules
1. Run `--check --diff` first, then the real run, then run it again: the second run must show **`changed=0`**.
2. Change servers only through Ansible, never by hand in Session Manager. The next run overwrites manual changes.
3. Every task that touches a secret gets `no_log: true`.
4. No IDs, account numbers or secrets in this folder. Servers are found by tag, and the account ID is read from AWS.
5. Run the NAT before the app, because the app needs the NAT for internet access.
