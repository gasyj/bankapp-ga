# BankApp: end-to-end DevSecOps project

An individual rebuild of the BankApp platform: a Java Spring Boot banking app delivered through a secure CI/CD pipeline onto AWS, with everything defined as code.

- **Architecture:** [docs/architecture/bankapp-architecture.png](docs/architecture/bankapp-architecture.png) (editable source: `bankapp-architecture.drawio`)
- **Build plan and progress:** [PLAN.md](PLAN.md)
- **Background and brief:** [PROJECT-SUMMARY.md](PROJECT-SUMMARY.md)

## Status

| Part | Status |
|---|---|
| Architecture diagram | Done (BANKAPPGA-1) |
| Terraform state backend (S3, native locking) | Done (BANKAPPGA-3) |
| Network: VPC, subnets, IGW, routes, NAT, security groups, key pair | Done (BANKAPPGA-4 to 10) |
| Bastion (IMDSv2, SSM) | Done (BANKAPPGA-11, PR #4) |
| Ansible server and stage/prod Docker hosts (Auto Scaling groups) | Built (BANKAPPGA-12, 16, PR #5); deploy playbooks to come |
| Jenkins, set up entirely by code (JCasC) | Done (BANKAPPGA-19, PR #6; BANKAPPGA-63, PR #10) |
| SonarQube with quality gate | Done (BANKAPPGA-20, PR #7) |
| Nexus: Maven and Docker repositories | Done (BANKAPPGA-21, PR #8) |
| BankApp code and non-root Dockerfile | Done (BANKAPPGA-13, PR #9) |
| Pipeline security gates: secrets, Dependency-Check, Trivy | Done (BANKAPPGA-44, PR #11) |
| RDS MySQL for stage and prod (reusable module, prod Multi-AZ) | Done (BANKAPPGA-22, 52, 53); failover tested 14 Dec; restore not yet practised |
| Ansible deploy by digest: pull image (BANKAPPGA-14), run container (BANKAPPGA-15) | Done (PR #16; run by Jenkins since PR #17) |
| Jenkins deploys to stage, approval, same release to prod (BANKAPPGA-37) | Done (PR #17); webhook and HTTPS on the domain still to do |
| Smoke tests after every deploy (BANKAPPGA-46) and automatic rollback (BANKAPPGA-45) | Done and demonstrated 13 Dec (PR #17) |
| ALB, DNS, monitoring | Planned (see PLAN.md) |

## Repository layout

```
infra/
  bootstrap/    one-time Terraform project: the S3 bucket that stores Terraform state
  terraform/    main stack: network, bastion, Ansible, Jenkins, SonarQube, Nexus, Docker hosts
  jenkins/      first-boot script, plugin list and JCasC file (jenkins.yaml) for Jenkins
  sonarqube/    first-boot script for SonarQube
  nexus/        first-boot script for Nexus
  docker/       Docker settings for the hosts that pull from Nexus
  ansible/      ansible.cfg and the dynamic AWS inventory
app/            BankApp source (Spring Boot), Dockerfile, security/ (gate exceptions)
docs/
  architecture/ diagram (.drawio source + .png)
Jenkinsfile     the pipeline
```

## Region

Everything runs in **eu-north-1 (Stockholm)**. The brief and the team project used eu-west-3/eu-west-1, but this AWS account is on the new AWS experience, where a managed service control policy allows only one Region (eu-west-1 was tested and denied). Global services (Route 53, and CloudFront/ACM in us-east-1 if needed) are the only exceptions.

---

# Infrastructure

## Prerequisites

| Tool | Version used |
|---|---|
| Terraform | 1.15.8 (code requires >= 1.10 for S3 native locking) |
| AWS provider | 6.75.0 (pinned `~> 6.0`, exact version in `.terraform.lock.hcl`) |
| AWS CLI | v2, profile `default` |
| SSH key | ed25519, generated locally (see the key pair section) |

## Step 1: state backend (once per account)

```bash
cd infra/bootstrap
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

Creates `bankapp-tfstate-<account-id>-eu-north-1`: versioned, SSE-S3 encrypted, all public access blocked, HTTPS-only bucket policy, old versions expire after 90 days. Protected by `prevent_destroy`; it is **never** part of the nightly destroy. Its own small state stays local (git-ignored).

## Step 2: main stack

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars
# set admin_cidr to your public IP /32:
echo "admin_cidr = \"$(curl -s https://checkip.amazonaws.com)/32\"" > terraform.tfvars

terraform init                # connects to the S3 backend
terraform fmt -check          # style
terraform validate            # consistency
terraform plan -out=tfplan    # review: expect 68 to add on an empty account
terraform apply tfplan        # about 2 minutes (NAT gateways are the slow part)
```

The SSH key must exist first: `ssh-keygen -t ed25519 -f ~/.ssh/bankapp -C "bankapp"`.

**Inputs** (`variables.tf`; defaults match the diagram):

| Variable | Default | Notes |
|---|---|---|
| `project` | `bankapp` | prefix for every name |
| `aws_region` / `aws_profile` | `eu-north-1` / `default` | |
| `vpc_cidr` | `172.16.0.0/16` | validated as a CIDR |
| `azs` | `eu-north-1a`, `eu-north-1b` | |
| `public_subnet_cidrs` | `172.16.1.0/24`, `172.16.2.0/24` | one per AZ (validated) |
| `private_subnet_cidrs` | `172.16.3.0/24`, `172.16.4.0/24` | one per AZ (validated) |
| `single_nat_gateway` | `false` | `true` = one shared NAT, half the cost |
| `admin_cidr` | none (required) | your IP /32; `0.0.0.0/0` is rejected |
| `public_key_path` | `~/.ssh/bankapp.pub` | public key only |

## What gets built

| File | Resources |
|---|---|
| `vpc.tf` | VPC `bankapp-vpc` (DNS support and hostnames on); default security group stripped of all rules |
| `subnets.tf` | `bankapp-public-subnet-a/b`, `bankapp-private-subnet-a/b` |
| `igw.tf` | `bankapp-igw` |
| `routes.tf` | `bankapp-public-rt` (0.0.0.0/0 → IGW); `bankapp-private-rt-a/b` |
| `nat.tf` | `bankapp-nat-a/b` with Elastic IPs; private default routes to each AZ's own NAT |
| `security_groups.tf` | 11 groups (`bankapp-<role>-sg`) and 35 rules |
| `keypair.tf` | `bankapp-key` (public key only) |
| `rds.tf` + `modules/rds/` | `bankapp-stage-db` and `bankapp-prod-db` (MySQL 8.4), each with its own subnet group and TLS-only parameter group |

**Outputs** (`terraform output`): `vpc_id`, `vpc_cidr`, `public_subnet_ids`, `private_subnet_ids`, `internet_gateway_id`, `nat_public_ips`, `security_group_ids` (by role), `key_pair_name`, `key_pair_fingerprint`. Later stories (servers, ALB, RDS) consume these.

## Resource dependencies

Terraform works out the order from references; this is the graph it follows (and reverses on destroy):

```
S3 state bucket (bootstrap, separate state)
        |
       VPC ──> default SG lockdown
        |
   ┌────┼──────────────┬───────────────┐
subnets  internet GW    security groups   (key pair: independent)
   |        |                |
   |   public route ──> public RT ──> public associations
   |        |                         
   |   Elastic IPs ──> NAT gateways (in public subnets) ──> private routes
   |                                                          |
   └──────────────────────> private RTs ──> private associations
                         security group rules (need both groups to exist)
```

Explicit `depends_on`: Elastic IPs and NAT gateways depend on the internet gateway (AWS requires it, but no argument references it).

## Security controls

| Control | Where |
|---|---|
| Remote state: encrypted, versioned, HTTPS-only, locked | `infra/bootstrap`, `versions.tf` |
| No secrets or personal data in the repo | `.gitignore` (state, tfvars, keys, `.env`); admin IP in git-ignored `terraform.tfvars` |
| Default security group has no rules (CIS) | `vpc.tf` |
| No automatic public IPs, even in public subnets | `subnets.tf` |
| Only the ALB (80/443) and the bastion (22, admin IP) accept internet traffic | `security_groups.tf` |
| Rules reference security groups, not IPs | `security_groups.tf` |
| Staging cannot reach the prod database | `security_groups.tf` |
| Databases cannot start outbound connections | `security_groups.tf` |
| SSH from `0.0.0.0/0` impossible (validation) | `variables.tf` |
| Private SSH key never in Terraform state | `keypair.tf` |
| Databases private, encrypted, TLS-only | `modules/rds/main.tf` |
| Database passwords made and kept by AWS, never in code or state | `modules/rds/main.tf` (`manage_master_user_password`) |
| Each environment's hosts can read only their own database secret | `docker_hosts.tf` |
| Jenkins can send SSM commands to the Ansible server only (no SSH key in Jenkins) | `jenkins.tf` |
| Only `main` can deploy to prod, and only after an admin approves (30-minute timeout) | `Jenkinsfile` |
| A release only becomes the rollback target after it passes health and smoke tests | `run-container.yml` |
| Prod database can't be deleted by accident | `rds.tf` (deletion protection) |

## Databases (BANKAPPGA-22, 52, 53)

One reusable module, `modules/rds/`, called once per environment from `rds.tf`:

| | Stage | Prod |
|---|---|---|
| Size | `db.t4g.micro` | `db.t4g.micro` |
| Multi-AZ (standby in the other AZ) | No | **Yes** |
| Automatic backups | 1 day | 1 day (the free plan's maximum; real prod would keep 7-35) |
| Deletion protection | Off | **On** |
| Encrypted, not public, TLS required | Yes | Yes |
| Admin password | Its own secret, made by AWS | Its own secret, made by AWS |
| Who can connect (security group) | Stage app hosts, DB-users Lambda | Prod app hosts, DB-users Lambda |
| Who can read the password (IAM) | Stage app role | Prod app role |

`terraform output db_endpoints` and `terraform output db_secret_arns` give the addresses and secret ARNs.

**Proof that stage can't reach prod** (11 Dec 2026, run on a stage Docker host through SSM):

| Test | Result |
|---|---|
| Read the stage DB secret | Allowed |
| Read the prod DB secret | `AccessDeniedException` (IAM) |
| Connect to the stage DB on 3306 | Connected |
| Connect to the prod DB on 3306 | Timed out (security group drops it) |

Two separate layers protect prod: IAM stops stage getting the password, and the security group stops
stage reaching the server even if the password leaked.

**How prod infrastructure changes are approved:**

1. Every change is made on a branch and merged through a pull request (one story per PR).
2. `terraform plan -out=tfplan` is reviewed before applying: destroys first, then changes, then adds.
3. `terraform apply tfplan` applies exactly the reviewed plan and nothing else.
4. Deletion protection means even an approved `destroy` can't remove the prod database without a separate, deliberate step.

On a team, a second person would approve the PR and the plan. Running Terraform from a pipeline with a manual
approval step (and no one applying from a laptop) is the next improvement.

### Failover and recovery (BANKAPPGA-22, 53)

**Deployment mode:** prod is a **Multi-AZ DB instance**: one standby in the other AZ, kept in sync, which takes
over if the main copy fails. It does **not** serve reads. That gives availability, not read scaling, which would
need read replicas.

**Failover test** (14 Dec 2026): `aws rds reboot-db-instance --db-instance-identifier bankapp-prod-db --force-failover`.

| | Result |
|---|---|
| Main copy | moved from `eu-north-1b` to `eu-north-1a` |
| App health on a prod host | stopped answering at 15:06:51, UP again at 15:07:14 (about 23 s), with no one touching the app |
| Smoke tests after the failover | 8/8 passed, including writes |

The app reconnects because it uses the RDS endpoint **name**: AWS points that name at the new main copy, and the
connection pool opens new connections. During the switch, requests hang instead of failing fast; a shorter
HikariCP connection timeout would give users a quick error instead.

**Recovery objectives** (RPO: how much data I can lose; RTO: how long until it works again):

| What goes wrong | How it's recovered | RPO | RTO |
|---|---|---|---|
| Main DB server or its AZ fails | Multi-AZ failover, automatic | 0 (the standby is kept in sync) | 1-2 min (23 s measured) |
| Data deleted or corrupted (a bad release, a wrong `DELETE`) | Point-in-time restore to a new instance (below). Multi-AZ doesn't help: it copies the mistake to the standby | about 5 min (transaction logs are saved every 5 min) | about 30-60 min |
| The whole region fails | Not covered: the account can only use eu-north-1 | - | - |

Backups are kept 1 day on the free plan, so a mistake has to be noticed within a day. Real prod would keep 7-35
days and copy snapshots to a separate backup account.

**Restore procedure** (point in time; **not yet practised**):

1. Find how far back I can go: `aws rds describe-db-instances --db-instance-identifier bankapp-prod-db --query 'DBInstances[0].LatestRestorableTime'`.
2. Restore to a **new** instance just before the mistake (a restore never overwrites the original):
   ```bash
   aws rds restore-db-instance-to-point-in-time \
     --source-db-instance-identifier bankapp-prod-db --target-db-instance-identifier bankapp-prod-db-restored \
     --restore-time <UTC time before the mistake> --db-subnet-group-name bankapp-prod-db-subnets \
     --db-parameter-group-name bankapp-prod-db-mysql84 --vpc-security-group-ids <db-prod security group> \
     --multi-az --manage-master-user-password --profile default --region eu-north-1
   ```
3. Check the data on the restored instance, then point the app at it: update `/bankapp/prod/db/endpoint` and
   `/bankapp/prod/db/secret-arn`, give the prod app role access to the new secret, and redeploy the current release.
4. Bring the restored instance under Terraform (import it, or rename it to replace the old one), then delete the old one.

Steps 3 and 4 touch Terraform-managed settings, which is why the restore needs practice on stage before I'd trust it in prod.

## Deploying with Ansible (BANKAPPGA-14, 15)

Jenkins runs these playbooks for every release (see the next section). To run one by hand, from `infra/ansible` on the Ansible server:

```bash
ansible-playbook playbooks/deploy.yml -e target_env=stage -e image_ref=<image.deploy_reference from release.json>
```

| Playbook | What it does |
|---|---|
| `pull-image.yml` (14) | Refuses anything that isn't a digest; the host logs in to Nexus with the pull-only login, pulls by digest, logs out, and checks Docker holds that digest |
| `run-container.yml` (15, 45, 46) | The host reads its own DB address and secret (SSM + Secrets Manager) and writes `/etc/bankapp/db.env` (root, 600); starts the container hardened; waits for health UP; runs the smoke test; checks the running digest; records `/etc/bankapp/last-good`. If any check fails, it rolls back (see below) |
| `deploy.yml` | Runs both |

Hosts are found by the dynamic inventory (`env_stage`, `env_prod` from the `Env` tag), so nothing is hand-copied after a rebuild.
The DB address and secret ARN come from SSM parameters `/bankapp/<env>/db/endpoint` and `/bankapp/<env>/db/secret-arn`, written by Terraform.

**Story 14 pulls instead of building.** Jenkins builds, scans and pushes the image once (BANKAPPGA-56).
Building it again on each host would run an image that was never scanned.

**Tested 11 Dec 2026 on stage** (release `1.0.0-20261211T225912Z-f43ca1e`): `failed=0`; the container runs
`@sha256:0773f3de…` as uid 10001 with a read-only filesystem, all capabilities dropped and `no-new-privileges`;
`db.env` is `root:root 600`; Flyway applied migration v1 on MySQL 8.4 over TLS; health shows `db: MySQL, UP`.

## Deploy pipeline, smoke tests and rollback (BANKAPPGA-37, 45, 46)

```
Publish release -> Deploy to stage -> Approve prod (main only) -> Deploy to prod
                        |                                            |
        infra/jenkins/deploy-via-ansible.sh <env> <deploy_reference>
          packs infra/ansible from this build's commit, sends it to the Ansible server with SSM Run Command,
          runs deploy.yml there, then reads back the result and the smoke-test XML
```

- **Deploy to stage** runs on every build. **Approve prod** and **Deploy to prod** run only on `main`:
  admin approves within 30 minutes, or the build stops and prod isn't touched.
- **Same release everywhere:** both deploys use `image.deploy_reference` from `release.json` (a digest).
- **One host at a time:** `serial: 1` and `max_fail_percentage: 0`. If the first prod host fails, the second is never touched.
- **Records:** `deployment-<env>.json` (release, commit, digest, result, previous last-good, approver, SSM command ID)
  archived in Jenkins; `/etc/bankapp/deploy-history.log` on each host; `/bankapp/<env>/last-good` in SSM.

**Smoke test** (`infra/ansible/files/smoke_test.py`, Python standard library only), run on each host after the deploy:
health and database UP, create a synthetic customer, open two accounts, deposit, transfer, an overdraft refused
with 422, the statement, then empty and close the accounts. The customer's email ends in `@smoke.invalid`, so
it can never be real. Results go to Jenkins as JUnit (the `smoke` package on the Tests page).

**Rollback** (`block` / `rescue` in `run-container.yml`): if health isn't UP within 5 minutes or a smoke test
fails, Ansible logs the app's last lines, starts `/etc/bankapp/last-good` again, smoke-tests it, and fails the
build with "ROLLED BACK on <host>". `last-good` is written only after a release passes, so a broken release can
never become the rollback target. If the restored release also fails, the build says "ROLLBACK FAILED".

**Tested:**

| Run | What happened |
|---|---|
| Branch build, 12 Dec | Gates, then stage deploy with 8/8 smoke tests; Approve prod and Deploy to prod **skipped** (not `main`) |
| Run A, 13 Dec (`bankapp` #1) | Release `1.0.0-20261213T214950Z-d21f8bd` to stage, approved by admin, then the **same digest** `sha256:56d7192b…` to both prod hosts, one after the other (host 2 started at 22:18:07, after host 1 passed at 22:18:03) |
| Run B, 13 Dec (demo branch, never merged) | `server.port: 9090` in the prod config passed every gate but failed health on stage. FAILED after 5 min 19 s, ROLLED_BACK to `56d7192b…` 26 s later with 8/8 smoke tests; `last-good` unchanged; prod untouched |

Run B used a branch so that a broken release never went into `main`. The rollback code is the same in both jobs.


## Destroy procedure (end of every working day)

```bash
cd infra/terraform           # NOT infra/bootstrap
terraform apply -var prod_db_deletion_protection=false   # 1 to change: turns off prod DB deletion protection
terraform plan -destroy      # optional: review what will go
terraform destroy            # type "yes"; about 10-15 minutes (the databases take longest)
terraform state list         # should print nothing
```

Then confirm nothing billable is left:

```bash
aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available,deleting --query "length(NatGateways)" --profile default --region eu-north-1
aws ec2 describe-addresses --query "length(Addresses)" --profile default --region eu-north-1
```

Both should print `0`.

- **Safe to destroy:** everything in `infra/terraform`. It rebuilds from code (tested 9 Dec 2026: 68 resources rebuilt in 1m41s).
- **Never destroyed:** the state bucket in `infra/bootstrap` (`prevent_destroy`). Removing it means losing all state history.
- **Changes on rebuild:** all resource IDs and the NAT public IPs. Nothing in the code depends on hand-copied IDs.
- **If your IP changed:** rerun the `echo ... > terraform.tfvars` line before `plan`.
- **Why the extra first step:** the prod database has deletion protection, so `destroy` alone fails on it. Turning it off is a deliberate, visible change. The next `apply` turns it back on (the default is `true`).
- **Rebuild time:** the databases take 10-20 minutes to create (prod Multi-AZ is the slowest).

## Cost

| Resource | Cost |
|---|---|
| State bucket | pennies per month |
| 2 NAT gateways + 2 Elastic IPs | ~$0.11/hour (~$0.90 per 8-hour day, ~$2.60 per 24 hours) |
| VPC, subnets, IGW, route tables, security groups, key pair | free |
| RDS stage (single-AZ `db.t4g.micro`, 20 GB) | covered by the free tier (750 hours a month of one micro database) |
| RDS prod (Multi-AZ `db.t4g.micro`, 20 GB) | not free tier: roughly twice a single database's hourly price, plus storage. Check Cost Explorer |

A Budget alarm is set in the account. Set `single_nat_gateway = true` to halve the NAT cost.

---

# CI/CD platform and pipeline

## Servers

All in the private subnets, no public IPs. I reach them with SSM port forwarding (`terraform output` prints the tunnel commands).

| Server | Fixed private IP | What sets it up |
|---|---|---|
| Jenkins | 172.16.3.10 | `infra/jenkins/setup.sh` installs Jenkins, its plugins and Trivy; JCasC (`jenkins.yaml`) configures the rest |
| SonarQube | 172.16.3.11 | `infra/sonarqube/setup.sh` starts SonarQube and PostgreSQL in Docker, creates the project, token and webhook |
| Nexus | 172.16.3.12 | `infra/nexus/setup.sh` mounts the data volume, starts Nexus, creates repositories, roles and service users |

The IPs are fixed so each server's config can point at the others without a circular Terraform dependency.

## Secrets: nothing in the code or the state

| Secret | Created by | Used by |
|---|---|---|
| Jenkins, SonarQube and Nexus admin passwords | Each server at first boot (random), stored in Secrets Manager | Me, when I log in |
| SonarQube token, Nexus `jenkins` login | SonarQube / Nexus at first boot | Jenkins |
| GitHub deploy key (read-only) | Me, once, by hand | Jenkins, to clone this private repo |
| NVD API key | Me, once, by hand | Dependency-Check |

Terraform creates the empty secrets and gives each server's IAM role only `PutSecretValue` on its own secrets,
so the values never pass through Terraform. The two secrets I created by hand survive the nightly destroy;
Terraform only looks up their ARNs (`data` sources). Jenkins reads secrets through the
AWS Secrets Manager Credentials Provider plugin: a secret tagged `jenkins:credentials:type` shows up as a
Jenkins credential, and the role may read only the ones it needs.

## Jenkins set up by code (BANKAPPGA-63)

After a rebuild Jenkins comes back with no manual steps:

- **Plugins** from `infra/jenkins/plugins.txt`, installed at first boot.
- **JCasC** (`infra/jenkins/jenkins.yaml`): admin user, SonarQube server, a Maven settings file for Nexus
  (no password in it: the login is added from Secrets Manager only during a build), GitHub's published SSH
  host key, and the jobs.
- **The `bankapp` job** clones `git@github.com:gasyj/bankapp-ga.git` with the deploy key and runs the root `Jenkinsfile` from `main`.
- **Tools:** Java comes from the server; Maven comes from the Maven Wrapper in `app/`, so every build uses the version pinned in Git.

## Pipeline stages

```
Checkout -> Secret scan -> Build and test -> SonarQube analysis -> Quality gate
         -> Dependency-Check -> Docker build -> Trivy image scan -> Publish release
         -> Deploy to stage -> Approve prod -> Deploy to prod      (the last two on main only)
```

| Stage | Fails the build when |
|---|---|
| Secret scan (Trivy) | A password, key or token is committed |
| Build and test | A test fails or line coverage is under 80% (JaCoCo) |
| Quality gate (SonarQube) | New code fails "Sonar way" (new issues, unreviewed hotspots, coverage, duplication) |
| Dependency-Check | A library has a vulnerability with CVSS 7 or more |
| Trivy image scan | The image has a fixable HIGH or CRITICAL vulnerability |
| Deploy to stage / prod | Health isn't UP in 5 minutes or a smoke test fails (the host is rolled back first) |
| Approve prod | Nobody approves within 30 minutes, or someone clicks Abort |

The Dependency-Check and Trivy reports and the test results are saved on every build, pass or fail.
Approved exceptions are time-limited and expire on their own: see
[app/security/SECURITY-EXCEPTIONS.md](app/security/SECURITY-EXCEPTIONS.md).

Proof the gates work (BANKAPPGA-44): branch builds failed on Swagger UI's DOMPurify (CVSS 10) and on 12 HIGH
Alpine packages; a demo branch (never merged) with commons-text 1.9 (Text4Shell, CVE-2022-42889) was
blocked by Dependency-Check; the `bankapp` job on `main` passes every stage.

---

# Design decisions: why it exists and one alternative

| Part | Why | Alternative considered |
|---|---|---|
| Single private repo (`app/`, `infra/`, `docs/`) | One place to review and trace everything | Separate app and infra repos: cleaner permissions, two PRs for cross-cutting changes |
| Feature branches + PRs, one commit per Jira story | Review trail; each story traceable to its commit | Commit to `main`: faster, no record of why |
| Architecture diagram before Terraform | Design decisions first; each box became a resource | Draw at the end: design happens by accident |
| Remote state in S3 | Shared, durable, versioned, encrypted | Local state: lost with the laptop, no locking; Terraform Cloud |
| Separate bootstrap project | Bucket must exist before `init` and survive every destroy | Shell script with the AWS CLI (team approach): simpler, no drift detection |
| S3 native locking (`use_lockfile`) | No extra resource | DynamoDB lock table: the older, now deprecated method |
| One file per concern; a module only where something is built more than once (RDS) | One VPC is easy to read as files; two databases must stay identical except where I choose | `modules/network`: worth it when building several VPCs |
| Hand-written resources | Understand and control every piece | `terraform-aws-modules/vpc`: faster, less learning |
| Two AZs | Survives an AZ failure; ALB and RDS Multi-AZ need 2 | One AZ: cheaper, single point of failure |
| `for_each` keyed by AZ letter | Stable addresses | `count`: positional, shifting indexes recreate resources |
| One private route table per AZ | Each AZ uses its own NAT | One shared private table: single NAT dependency |
| One NAT per AZ (switchable) | Matches the diagram; resilient; no cross-AZ data | One shared NAT: half the cost |
| Managed NAT gateway | No patching, scales | NAT instance: cheaper, self-managed |
| Security groups reference groups | Survive Auto Scaling IP changes | CIDR rules: break when IPs change |
| Rules as separate resources from one table | Readable policy; no dependency cycles | Inline `ingress {}` blocks |
| Bastion + SSH | Matches the diagram; Ansible needs SSH | SSM Session Manager: no port 22, IAM-controlled, logged |
| Key generated locally, public key uploaded | Private key never in state | `tls_private_key`: private key in plain text in state |
| Naming `<project>-<env>-<component>-<az>` | Consistent, sortable, one variable | Team prefix `19thoct` (shared account) |
| Servers set themselves up at first boot (user data + API calls) | Rebuild is one `terraform apply`, no clicking | Ansible after boot: more flexible, one more step to run |
| Servers make their own passwords and store them in Secrets Manager | Passwords never in code, user data or state | `random_password` in Terraform: simpler, but the password sits in the state file |
| Fixed private IPs for Jenkins, SonarQube, Nexus | Breaks the circular dependency between servers | Private DNS names (Route 53 private zone): nicer, one more resource |
| Jenkins Configuration as Code (JCasC) | Jenkins is rebuilt nightly; config must come back identical | Back up `JENKINS_HOME`: restores everything, but config isn't reviewed in Git |
| Secrets Manager credentials plugin | Jenkins never stores secrets on its disk; IAM controls which it can read | Jenkins' own credential store: secrets lost on every rebuild |
| Read-only GitHub deploy key | Access to one repo only, can't push | Personal access token: tied to my account and all my repos |
| GitHub host key pinned from GitHub's published list | Jenkins can't be tricked into sending the key to a fake server | "Accept first connection": trusts whatever answers first |
| Maven Wrapper instead of a Jenkins Maven tool | The Maven version is pinned in Git, same on my laptop and Jenkins | Jenkins global tool: one more thing to configure and keep in step |
| "Build once" Dockerfile (packages the tested jar) | The image holds exactly the jar that was tested and scanned | Multi-stage build: self-contained, but compiles a second time |
| `apk upgrade` in the Dockerfile | Gets Alpine security fixes before the base image is rebuilt | Wait for a new base image; or pin by digest and update with Renovate |
| Dependency-Check and Trivy | Dependency-Check covers Java libraries; Trivy also covers OS packages and the Java runtime | Trivy alone: faster, one tool, but the brief names Dependency-Check |
| Thresholds: CVSS ≥ 7 / HIGH and CRITICAL with a fix | Blocks serious issues without blocking on things nobody can fix yet | Fail on everything: safest, but releases stop for unfixable findings |
| Exceptions expire in the tool itself (`until`, `expired_at`) | A forgotten exception stops working on its own | A spreadsheet of exceptions: relies on people remembering |
| Swagger UI off in prod | Removes a vulnerable page and hides the API map from attackers | Remove SpringDoc completely: no docs page in dev either |
| Docker Compose with MySQL for local runs, passwords from a git-ignored `.env` (BANKAPPGA-43) | Tests the real `prod` profile, MySQL 8.4.11 and container hardening on a laptop, with no passwords in Git | H2 in memory only: simpler, but MySQL-only problems show up first on stage |
| Test pipeline changes on a branch with a throwaway job | `main` never gets a broken Jenkinsfile | Multibranch pipeline: builds every branch automatically (planned with the webhook) |
| Reusable RDS module called per environment | Stage and prod can only differ where I pass different inputs | Copy the resource twice: quicker, but the copies drift apart |
| A separate database per environment | Stage testing can never touch prod data; separate secrets and firewalls | One server with two schemas: cheaper, but one password or mistake reaches both |
| Prod Multi-AZ, stage single-AZ | Prod survives an AZ failure with automatic failover; stage doesn't need to | Multi-AZ for both: closer match, double the cost |
| AWS makes and keeps the DB password (`manage_master_user_password`) | Password never in code or state; AWS can rotate it | `random_password` in Terraform: the password sits in the state file |
| `require_secure_transport = 1` | The database refuses unencrypted connections, whatever the app does | Rely on the app's connection settings |
| Deletion protection on prod only | Prod can't be deleted by accident, even by `terraform destroy`; stage stays easy to rebuild | `prevent_destroy` in Terraform: only stops Terraform, not the console or CLI |
| Each app role reads only its own DB secret | A broken-into stage host can't get the prod password | One shared app role: simpler, no isolation |
| Ansible pulls the image by digest instead of building it | Hosts run exactly the image that was scanned | Build on each host: what story 14's title suggests, but unscanned and could differ per host |
| The host fetches its own DB password at deploy time | The password never passes through the Ansible server or its output; stage can't fetch prod's | Ansible Vault: password encrypted in Git, a second copy that rotation in AWS would break |
| DB address in SSM Parameter Store, written by Terraform | Survives the nightly rebuild with no hand-copying | Pass it as an Ansible variable: must be updated after every rebuild |
| `command` module for Docker instead of `community.docker` | No extra collection; each command reads plainly | `community.docker.docker_container`: idempotent, more features |
| Container hardening (`--read-only`, `--cap-drop ALL`, `no-new-privileges`, memory limit) | Limits what an attacker can do inside a broken-into app | Defaults: writable filesystem and Docker's default capabilities |
| Jenkins runs Ansible through SSM Run Command | No SSH key in Jenkins, no port 22 between them; IAM limits it to the Ansible server; every command logged | SSH Agent plugin with a key in Jenkins: live log, but a key to store and rotate |
| Playbooks sent from the build's own checkout | The deploy always uses the playbooks from the commit being released | Keep a copy on the Ansible server: drifts from Git |
| Manual approval before prod, `main` only, 30-minute timeout | A person checks stage before prod; a forgotten build can't deploy later | Continuous deployment: needs stronger tests and monitoring first |
| Smoke test on each host with synthetic data | Tests real banking actions where the app runs; nothing to install; no real data touched | Postman/Newman from Jenkins: more features, but Jenkins can't reach the hosts and needs more tools |
| Rollback inside Ansible (`block` / `rescue`) | The check and the rollback happen on the host in one run | A separate Jenkins rollback stage: logic split across two tools |
| Roll back to `last-good`, written only after a release passes | The rollback target is always a release that worked | "Previous image": could itself be broken |
| `serial: 1` with `max_fail_percentage: 0` | One prod host keeps serving; a failure stops before the second host | All hosts at once: faster, but a bad release hits everything |
| Rollback demonstrated with a broken config, not a broken migration | Rollback can't undo database changes | Backward-compatible migrations (expand, then contract) and backups |

# Known risks and gaps

| Risk / gap | Why it exists | Better option |
|---|---|---|
| Long-lived IAM access key for the `default` profile | Already set up on this account | Short-lived credentials: `aws login` / IAM Identity Center (SSO) |
| Branch protection not enforced | GitHub Free doesn't enforce rulesets on private repos; the `protect-main` ruleset exists but is advisory | GitHub Pro/Team; meanwhile the PR habit is the control |
| Admin IP allow-list breaks when the home IP changes | Residential IPs are dynamic | SSM Session Manager (no IP rules) |
| NAT public IPs change on every rebuild | Elastic IPs are released on destroy | Keep EIPs in a separate, persistent stack if anything allow-lists them |
| No VPC Flow Logs yet | Cost of log storage | Flow logs to CloudWatch or S3 for incident investigation |
| No VPC endpoints yet | Kept the network story focused | S3 gateway endpoint (free) to cut NAT data charges |
| Servers allowed all outbound | Updates and image pulls through NAT | Per-port egress rules or an egress proxy |
| Builds run on the Jenkins controller | One small server; saves vCPU quota | Separate build agents, so a build can't touch Jenkins itself |
| Docker registry over HTTP inside the VPC | No certificate yet | TLS through the ALB or a certificate on Nexus |
| SonarQube and Jenkins history lost on every destroy | No persistent volumes for them | Separate EBS volumes with snapshots, like Nexus |
| `sonarqube:community` image not pinned | Tag kept simple | Pin the exact version or digest |
| Maven Wrapper download not checked by SHA-256 | Not set yet | Add `distributionSha256Sum` to `maven-wrapper.properties` |
| Builds started by hand | The GitHub webhook needs the ALB and domain | Webhook with a path filter once the ALB is up |
| No headroom in the vCPU quota (16 used of 16) | Free plan limit | Ask AWS for a quota increase, or smaller instances |
| Exceptions approved by me (solo project) | No second person | A team lead or security reviewer approves the PR |
| `apk upgrade` makes image builds less reproducible | Patches arrive between builds | Pin the base image by digest and update it with Renovate; every build is scanned anyway |
| `management.endpoint.health.show-details: always` in prod | Copied from the team's config | `when-authorized`, so details need a login, and `/actuator/metrics` behind a login (BANKAPPGA-48) |
| Database backups kept 1 day | The free plan refuses more (`FreeTierRestrictionError`) | 7-35 days on a paid plan, plus snapshots copied to a separate backup account |
| No final snapshot when a database is deleted | Rebuilt daily with no real data | `skip_final_snapshot = false` in real prod |
| Apps connect as the admin user for now | The DB-users Lambda isn't built yet | Separate least-privilege users per app, created by the Lambda |
| Stage database is single-AZ | Cost | Multi-AZ, so stage tests failover the same way as prod |
| Prod changes approved by me alone (solo project) | No second person | A second reviewer on the PR and plan; Terraform applied from a pipeline with approval |
| App has no authentication (no Spring Security): anyone who reaches it can use the API | Team's app code had none | Spring Security with OAuth2/OIDC |
| A failed release is detected after up to 5 minutes, and stage is down until the rollback | The old container is removed before the new one starts | Blue/green: start the new one alongside and switch only when healthy |
| Prod rollback not demonstrated (prod only gets releases that passed stage) | Would need a fake prod-only failure | A failure drill on prod, e.g. block the prod database for one deploy |
| Branch builds deploy to stage and replace its release | One stage environment | Branch builds stop after publish, or use short-lived environments |
| SSM returns the Ansible log only at the end, and cuts output at about 24,000 characters | Limit of SSM Run Command output | Send command output to CloudWatch Logs or S3 |
| A new host has no `last-good`, so it can't roll back; `last-good` resets after a rebuild | Hosts and SSM parameters are rebuilt nightly | Seed `last-good` from SSM at boot; keep releases outside the nightly destroy |
| A few seconds' downtime per deploy (old container removed, then new one started) | One host per environment | Rolling or blue/green deploy behind the ALB |
| App connects to RDS with `sslMode=REQUIRED` (encrypted, server certificate not checked) | Java doesn't trust the RDS CA by default | `VERIFY_IDENTITY` with the RDS CA bundle in a trust store |
| NVD database downloaded again after every rebuild (15 minutes on the first build) | Jenkins disk isn't persistent | Keep the Dependency-Check data on a persistent volume or a shared cache |
