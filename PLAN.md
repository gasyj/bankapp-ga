# Build Plan: Individual End-to-End BankApp Project

One week, my own private repo and AWS account. Details are in [PROJECT-SUMMARY.md](PROJECT-SUMMARY.md).
For every part: write in the README why it exists and one alternative I considered.

## Day 0: decisions to confirm first
- [x] Region: eu-north-1 (account is locked to it; eu-west-1 is blocked)
- [x] AWS account and CLI profile: `default` (712592479971)
- [ ] `yoriyori.buzz` hosted zone exists in that account
- [ ] Get the BankApp source code into `app/` (rebuilt and understood, not blindly copied)

## Mon–Tue: foundations
- [ ] Private GitHub repo: `app/`, `infra/`, one Jenkinsfile; branch protection on `main`
- [x] AWS Budget alarm (set in the console)
- [ ] Terraform S3 backend with locking
- [ ] Terraform modules: network (VPC, subnets, routes), bastion, Jenkins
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
- [ ] Architecture diagram matching what Terraform builds
- [ ] README and runbook (rebuild, roll back, rotate secrets)
- [ ] Full destroy-and-rebuild to prove reproducibility

## Progress notes

<!-- Claude adds dated notes here as tasks are completed. -->
