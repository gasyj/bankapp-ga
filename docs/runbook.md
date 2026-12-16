# Runbook: build, use and destroy

How I build the platform from nothing, get into the servers, and tear it all down at the end of the day.
The short version is in the [README](../README.md).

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
terraform plan -out=tfplan    # review: expect 128 to add on an empty account
terraform apply tfplan        # about 20-30 minutes (the databases are the slow part)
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

The network and databases are below. The servers (bastion, Jenkins, SonarQube, Nexus, Ansible and the stage and prod Docker hosts) each have their own file: `bastion.tf`, `jenkins.tf`, `sonarqube.tf`, `nexus.tf`, `ansible.tf`, `docker_hosts.tf`.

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

**Outputs** (`terraform output`): `vpc_id`, `vpc_cidr`, `public_subnet_ids`, `private_subnet_ids`, `internet_gateway_id`, `nat_public_ips`, `security_group_ids` (by role), `key_pair_name`, `key_pair_fingerprint`, plus the tunnel and password commands for each server and the database endpoints.

## Getting into the servers

Everything except the bastion is in private subnets with no public IP. I reach the web UIs through SSM port forwarding, so no port has to be opened and my home IP doesn't matter:

```bash
terraform output -raw jenkins_tunnel_command     # then open http://localhost:8080
terraform output -raw sonarqube_tunnel_command   # http://localhost:9000
terraform output -raw nexus_tunnel_command       # http://localhost:8081
```

The `*_password_command` outputs read each admin password from Secrets Manager. I pipe them to the clipboard instead of printing them.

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

- **Safe to destroy:** everything in `infra/terraform`. It rebuilds from code (rebuilt many times; 128 resources on 14 Dec 2026).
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
