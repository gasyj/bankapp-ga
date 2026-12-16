# Build Plan: Individual End-to-End BankApp Project

One week, my own private repo and AWS account. The brief is in [docs/BankApp DevSecOps project onboarding summary.pdf](docs/BankApp%20DevSecOps%20project%20onboarding%20summary.pdf).
For every part: write in the README why it exists and one alternative I considered.

## Day 0: decisions to confirm first
- [x] Region: eu-north-1 (account is locked to it; eu-west-1 is blocked)
- [x] AWS account and CLI profile: `default` (712592479971)
- [ ] `yoriyori.buzz` hosted zone exists in that account
- [x] Get the BankApp source code into `app/` (team's Java code reused and credited, explained and studied; DevSecOps parts my own) (BANKAPPGA-13, PR #9)

## Mon–Tue: foundations
- [x] Private GitHub repo `gasyj/bankapp-ga`; `protect-main` ruleset (not enforced on a free private repo: documented in README)
- [x] AWS Budget alarm (set in the console)
- [x] Terraform S3 backend with locking (`infra/bootstrap`, native S3 lockfile)
- [x] Terraform network: VPC, subnets, IGW, routes, NAT per AZ, security groups, key pair (plain files in `infra/terraform`, no modules yet)
- [x] Terraform: bastion with IMDSv2 and SSM (BANKAPPGA-11, PR #4)
- [x] Terraform: Ansible server and dynamic inventory (BANKAPPGA-12, PR #5; story stays open until the deploy works)
- [x] Terraform: Docker hosts in Auto Scaling groups (BANKAPPGA-16), Jenkins (BANKAPPGA-19, PR #6), SonarQube (BANKAPPGA-20, PR #7)
- [x] Jenkins configured with JCasC (no manual clicking after a rebuild) (BANKAPPGA-19, 63, PR #10)

## Wed: platform services
- [x] Nexus (Maven + Docker repos, "allow once" write policy, setup script, daily data snapshots) (BANKAPPGA-21, PR #8)
- [x] SonarQube (project, token, webhook and quality gate set up by script) (BANKAPPGA-20, PR #7)
- [x] RDS MySQL for stage and prod: reusable module, prod Multi-AZ, deletion protection, AWS-managed passwords (BANKAPPGA-53)
- [x] Failover test with the app reconnecting (BANKAPPGA-22, 53; 14 Dec: 1b to 1a, app back in about 23 s)
- [ ] Practise a point-in-time restore on stage
- [x] Flyway database migrations (run by the app at start-up; v1 applied on stage 11 Dec)
- [ ] DB-users Lambda (`bankapp_app`, `bankapp_migrate`) with `time_sleep` for the IAM delay
- [x] Secrets Manager; Jenkins reads its Nexus login, SonarQube token, deploy key and NVD key from Secrets Manager

## Thu: pipeline to the image
- [x] Build, unit tests, JaCoCo coverage (BANKAPPGA-63, PR #10)
- [x] OWASP Dependency-Check and SonarQube quality gate (BANKAPPGA-44, PR #11)
- [x] Trivy image scan (improvement), plus a Trivy secret scan (BANKAPPGA-44, PR #11)
- [x] Image pushed to Nexus; release ID + digest in `release.json`; release ID as image label (BANKAPPGA-56)
- [ ] Path filter so only relevant changes trigger the pipeline
- [ ] Screenshot one failed build per gate (Dependency-Check and Trivy done; SonarQube gate still to show)

## Fri: deploy and rollback
- [x] Staging and prod Docker hosts with separate IAM roles (proved 11 Dec: stage denied the prod DB secret, and blocked from the prod DB)
- [ ] Prod Auto Scaling group behind ALB (more than one host); new hosts start last-good on boot
- [x] Ansible deploy by digest to stage, with health and database check (BANKAPPGA-14, 15; 11 Dec)
- [x] Deploy to prod; smoke test; last-good in SSM; Jenkins calls Ansible (BANKAPPGA-37, 46, PR #17)
- [x] Manual approval before prod (BANKAPPGA-37)
- [x] Automated rollback (BANKAPPGA-45, PR #17)
- [ ] Rollback after a rebuild (keep last-good images safe; seed last-good on new hosts)
- [ ] Actuator lockdown (`/actuator/metrics` needs login) and Swagger off in prod (Swagger done in BANKAPPGA-44; Actuator still to do, BANKAPPGA-48)
- [x] Run A (good deploy) and Run B (broken deploy, auto rollback) evidence (13 Dec)

## Sat: monitoring
- [ ] New Relic dashboards
- [ ] Alert that fires on a failed health check

## Sun: prove and document
- [ ] Architecture diagram matching what Terraform builds (draft merged in PR #1; recheck at the end)
- [ ] README and runbook (rebuild, roll back, rotate secrets): infrastructure and pipeline parts written
- [ ] Full destroy-and-rebuild to prove reproducibility

## Progress notes

<!-- Dated notes as tasks are completed. -->
- **7 Dec 2026:** repo created and pushed; architecture diagram drafted (PR #1, BANKAPPGA-1).
- **8 Dec 2026:** state bucket created and verified (PR #2, BANKAPPGA-3). Network built story by story (BANKAPPGA-4 to 10), one commit each; destroyed at end of day (68 resources).
- **9 Dec 2026:** network rebuilt from code in 1m41s (68 resources), proving repeatability. PR #3 opened. README infrastructure section written. Admin IP had changed overnight: refreshed in `terraform.tfvars`.
- **11 Dec 2026:** RDS MySQL for stage and prod from a reusable module, prod Multi-AZ, deletion protection; stage proved unable to read prod's secret or reach prod's DB (BANKAPPGA-53, PR #14). Secret scan made offline after a Maven Central rate limit failed two builds. First deploy: Ansible pulled release `1.0.0-20261211T225912Z-f43ca1e` by digest to stage, Flyway created the schema on MySQL, health and DB UP (BANKAPPGA-14, 15).
- **12 Dec 2026:** Jenkins now deploys through Ansible via SSM Run Command, with smoke tests and automatic rollback (BANKAPPGA-45, 46, PR #17). Branch build: stage deployed, 8/8 smoke tests, prod stages skipped. Destroyed at end of day (128 resources).
- **13 Dec 2026:** Run A: release `1.0.0-20261213T214950Z-d21f8bd` to stage, approved, same digest to both prod hosts one at a time (BANKAPPGA-37). Run B: a broken release (wrong port, demo branch) failed stage health and was rolled back in 26 s; prod untouched. Destroyed at end of day.
- **14 Dec 2026:** README for 45/46 merged (PR #18); team story references fixed (PR #19). Docker Compose for local MySQL tested (BANKAPPGA-43). Docker restart test on stage: app back in 23 s (BANKAPPGA-16). Forced RDS failover on prod: app back in about 23 s, smoke tests 8/8 (BANKAPPGA-22, 53).
- **10 Dec 2026:** SonarQube (PR #7) and Nexus (PR #8) built with hands-free setup. BankApp code and "build once" Dockerfile added (PR #9). Jenkins now clones the private repo with a read-only deploy key and runs the Jenkinsfile (BANKAPPGA-63, PR #10). Security gates added: secret scan, Dependency-Check, Trivy, with time-limited exceptions (BANKAPPGA-44, PR #11). The gates found real issues: Swagger UI's DOMPurify (CVSS 10; Swagger off in prod, exception EX-001 until 24 Dec) and 12 HIGH Alpine packages (fixed with `apk upgrade`). A demo branch with Text4Shell was blocked. `bankapp` job on `main` green.
