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
| Servers, ALB, DNS, databases, pipeline, deploy, monitoring | Planned (see PLAN.md) |

## Repository layout

```
infra/
  bootstrap/    one-time Terraform project: the S3 bucket that stores Terraform state
  terraform/    main stack: network now; servers, ALB, RDS to follow
docs/
  architecture/ diagram (.drawio source + .png)
app/            BankApp source (to come)
Jenkinsfile     pipeline (to come)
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
