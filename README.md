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
| Push to Nexus, deploy, rollback, ALB, DNS, databases, monitoring | Planned (see PLAN.md) |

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

## Destroy procedure (end of every working day)

```bash
cd infra/terraform           # NOT infra/bootstrap
terraform plan -destroy      # optional: review what will go
terraform destroy            # type "yes"; about 2 minutes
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

## Cost

| Resource | Cost |
|---|---|
| State bucket | pennies per month |
| 2 NAT gateways + 2 Elastic IPs | ~$0.11/hour (~$0.90 per 8-hour day, ~$2.60 per 24 hours) |
| VPC, subnets, IGW, route tables, security groups, key pair | free |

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
         -> Dependency-Check -> Docker build -> Trivy image scan
```

| Stage | Fails the build when |
|---|---|
| Secret scan (Trivy) | A password, key or token is committed |
| Build and test | A test fails or line coverage is under 80% (JaCoCo) |
| Quality gate (SonarQube) | New code fails "Sonar way" (new issues, unreviewed hotspots, coverage, duplication) |
| Dependency-Check | A library has a vulnerability with CVSS 7 or more |
| Trivy image scan | The image has a fixable HIGH or CRITICAL vulnerability |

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
| One file per concern, no modules yet | One VPC; easy to read | `modules/network`: worth it when building several VPCs |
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
| Test pipeline changes on a branch with a throwaway job | `main` never gets a broken Jenkinsfile | Multibranch pipeline: builds every branch automatically (planned with the webhook) |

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
| `management.endpoint.health.show-details: always` in prod | Copied from the team's config | `when-authorized` (story 62) |
