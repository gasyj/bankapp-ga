# Build Plan: Individual End-to-End BankApp Project

One week, my own private repo and AWS account. Details are in [PROJECT-SUMMARY.md](PROJECT-SUMMARY.md).
For every part: write in the README why it exists and one alternative I considered.

## Day 0: decisions to confirm first
- [x] Region: eu-north-1 (account is locked to it; eu-west-1 is blocked)
- [x] AWS account and CLI profile: `default` (712592479971)
- [ ] `yoriyori.buzz` hosted zone exists in that account
- [ ] Get the BankApp source code into `app/` (rebuilt and understood, not blindly copied)

## Mon–Tue: foundations
- [x] Private GitHub repo `gasyj/bankapp-ga`; `protect-main` ruleset (not enforced on a free private repo: documented in README)
- [x] AWS Budget alarm (set in the console)
- [x] Terraform S3 backend with locking (`infra/bootstrap`, native S3 lockfile)
- [x] Terraform network: VPC, subnets, IGW, routes, NAT per AZ, security groups, key pair (plain files in `infra/terraform`, no modules yet)
- [x] Terraform: bastion with IMDSv2 and SSM (BANKAPPGA-11, PR #4)
- [ ] Terraform: Ansible server (BANKAPPGA-12)
- [ ] Terraform: Docker hosts, Jenkins, SonarQube
- [ ] Jenkins configured with JCasC (no manual clicking after a rebuild)

## Wed: platform services
- [ ] Nexus (Maven + Docker repos, "allow once" write policy, setup script)
- [ ] SonarQube
- [ ] RDS MySQL + Flyway
- [ ] DB-users Lambda (`bankapp_app`, `bankapp_migrate`) with `time_sleep` for the IAM delay
- [ ] Secrets Manager / SSM; Jenkins reads its Nexus login from Secrets Manager

## Thu: pipeline to the image
- [ ] Build, unit tests, JaCoCo coverage
- [ ] OWASP Dependency-Check and SonarQube quality gate
- [ ] Trivy image scan (improvement)
- [ ] Image pushed to Nexus; release ID + digest in `release.json`; release ID as image label
- [ ] Path filter so only relevant changes trigger the pipeline
- [ ] Screenshot one failed build per gate

## Fri: deploy and rollback
- [ ] Staging and prod Docker hosts with separate IAM roles (prove staging can't read prod secrets)
- [ ] Prod Auto Scaling group behind ALB (more than one host); new hosts start last-good on boot
- [ ] Ansible deploy by digest; health check; smoke test; last-good in SSM
- [ ] Manual approval before prod
- [ ] Automated rollback, including after a rebuild (keep last-good images safe)
- [ ] Actuator lockdown (`/actuator/metrics` needs login) and Swagger off in prod
- [ ] Run A (good deploy) and Run B (broken deploy, auto rollback) evidence

## Sat: monitoring
- [ ] New Relic dashboards
- [ ] Alert that fires on a failed health check

## Sun: prove and document
- [ ] Architecture diagram matching what Terraform builds (draft merged in PR #1; recheck at the end)
- [ ] README and runbook (rebuild, roll back, rotate secrets): infrastructure part written
- [ ] Full destroy-and-rebuild to prove reproducibility

## Progress notes

<!-- Claude adds dated notes here as tasks are completed. -->
- **7 Dec 2026:** repo created and pushed; architecture diagram drafted (PR #1, BANKAPPGA-1).
- **8 Dec 2026:** state bucket created and verified (PR #2, BANKAPPGA-3). Network built story by story (BANKAPPGA-4 to 10), one commit each; destroyed at end of day (68 resources).
- **9 Dec 2026:** network rebuilt from code in 1m41s (68 resources), proving repeatability. PR #3 opened. README infrastructure section written. Admin IP had changed overnight: refreshed in `terraform.tfvars`.
