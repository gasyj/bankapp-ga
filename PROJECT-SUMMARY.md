# Individual End-to-End BankApp Project: Summary

Source: `docs/BankApp DevSecOps project onboarding summary.pdf` (7 Dec 2026). This file is a Markdown version of that PDF for Claude to read.

## Goal

Take a Java banking app (BankApp) and give it a secure, automated path from a code change to production on AWS. A Jenkins pipeline builds, tests and security-scans every change. It is packaged as a Docker image, tested on staging, and reaches production only after manual approval. A failed deploy rolls back automatically.

"Done" means:
1. **Rebuildable from code.** Terraform creates the whole platform (the environment gets wiped on a schedule).
2. **Nothing unsafe reaches production.** Failed tests, vulnerable libraries or a failed quality gate stop the build.
3. **Every release is traceable and repeatable.** Unique release ID plus exact image digest.
4. **A bad deploy undoes itself.** The pipeline restores the last healthy release and notifies the team.

Team repos (reference only, do not copy): `CloudHight/19th-Oct-2026-Jenkins-Containerization-Project` (infra) and `esratokgoz/Bankapp-Application-Repo` (app + Jenkinsfile).

## Architecture

GitHub push → webhook → Jenkins. Jenkins builds and tests, scans with OWASP Dependency-Check and SonarQube, and pushes one Docker image to Nexus. Ansible deploys that exact image to staging, then to prod after approval.

- Staging host (Docker) and prod hosts (Auto Scaling group behind a load balancer with health checks).
- Each environment has its own Docker hosts and IAM role: staging cannot read prod logins.
- Hosts pull the image from Nexus and read their DB login from Secrets Manager themselves.
- RDS MySQL with two limited logins, created by a Lambda.
- Last healthy release per environment is stored in SSM: `/bankapp/<env>/last-good` in my build (the team used a `/19thoct/` prefix).
- New Relic for metrics and alerts. Route 53 for DNS. Bastion host for access.

### Pipeline stages
1. Checkout, build, unit tests with coverage (Maven, JaCoCo).
2. Security gates: OWASP Dependency-Check, SonarQube quality gate.
3. Build the Docker image, push to Nexus, record release ID and digest in `release.json`.
4. Deploy to staging, health check, smoke test, save as last-good.
5. Manual approval.
6. Deploy to prod, health check, save as last-good.
7. If a health check fails at 4 or 6: roll back to last-good and fail the build.

## Tech stack

| Layer | Tool | Role |
|---|---|---|
| App | Java 21, Spring Boot 4.1.3, Spring Security 7, Maven | The BankApp, built and unit-tested by Maven |
| Database | Amazon RDS MySQL, Flyway | Accounts and transactions; Flyway applies schema changes at startup |
| Cloud | AWS: VPC, subnets, ALB, Auto Scaling, EC2, Route 53 | Network, servers, load balancers |
| IaC | Terraform | Builds the whole AWS environment |
| Configuration | Ansible | Deploys the app container to staging and prod hosts |
| CI/CD | Jenkins (declarative Jenkinsfile) | Pipeline from build to production |
| Code quality | SonarQube | Analysis and quality gate |
| Dependency scan | OWASP Dependency-Check | Fails the build on known-vulnerable libraries |
| Coverage | JaCoCo | Test coverage |
| Artifacts | Nexus | Private Maven repo and Docker registry; releases cannot be overwritten |
| Containers | Docker | App runs as a container; deploys use the image digest |
| Secrets | Secrets Manager, SSM Parameter Store, Jenkins credentials | DB logins, tokens, last-good record |
| DB users | AWS Lambda | Creates `bankapp_app` and `bankapp_migrate` MySQL logins |
| Monitoring | New Relic | Metrics, dashboards, alerts |
| Team tools | GitHub, Jira, Slack | Review, stories, updates |

## Key decisions and trade-offs (must be able to defend these)

| Decision | Why | Trade-off / alternative |
|---|---|---|
| Deploy by image digest (`bankapp@sha256:…`), not tag | Tags can move; digests can't. Staging and prod run identical bytes | Digests are unreadable, so each release also gets an ID `version-build-commit` (e.g. `1.0.0-2-4bd5f58`) |
| Nexus write policy "allow once" | Released versions can never be overwritten | A failed push needs a new build number |
| Build once, promote the same image | What was tested on staging reaches prod | Environment differences must live in config, not the image |
| Last-good release in SSM | Rollback target survives a Jenkins rebuild | Alternatives: Jenkins file, Nexus tag. SSM doesn't survive an account wipe |
| Auto rollback that still fails the build | Customers get the old version fast; team still sees red | No rollback on Abort: a person who stops a build stays in control |
| Only "not found" allowed when reading last-good | Any other error stops the deploy: never deploy without a way back | The very first deploy has nothing to roll back to |
| Manual approval before prod | A person signs off every prod release | Slower than continuous deployment |
| Hosts read their own secrets | Jenkins passes only secret names; host IAM roles read values | Every host role must be kept tight per environment |
| Two limited DB logins, not the RDS master | `bankapp_app` reads/writes data, `bankapp_migrate` changes schema; master never leaves AWS | Needs a Lambda; IAM delay can fail the first build |
| Swagger / API docs off in prod | Hides the API map from attackers | Testers use staging for docs |
| Terraform applied only from `main`, by the lead, with a saved plan | Stops surprise changes and destroys | One person is a bottleneck |
| Environment wiped on a schedule | Saves cost, proves reproducibility | Jenkins must be set up again each time (fix: JCasC) |

## What the team built (reference)

Full commit-to-prod path demoed on 4 Dec, including rollback: Terraform builds VPC, bastion, Jenkins, SonarQube, Nexus (own ALB), staging/prod Docker hosts, RDS, Route 53. All gates stop bad builds. 29 tests pass in `mvn verify`. Immutable promotion with release ID, digest, `release.json`. Nexus setup script runs after each rebuild. Lambda-created least-privilege DB logins. Automated rollback (Run B: rolled back in about 4 min). 3-check staging smoke test. New Relic dashboards and alerts. Architecture, setup and runbook docs.

## Known gaps (worth fixing in my version)

- **Actuator lockdown (CT-63):** `/actuator/metrics` needs a login; `/actuator/health` stays open for the load balancer.
- **API docs hidden in prod (CT-64):** `/v3/api-docs` should return 404 in prod.
- **Jenkins reads its Nexus login from Secrets Manager (CT-60 part 2).**
- **Automate Jenkins setup (CT-65):** use Jenkins Configuration as Code (JCasC).
- **Rollback right after a rebuild:** a fresh Nexus is empty, so the last-good image may be gone.
- **New host after a crash:** Auto Scaling replaces a host, but it starts without the app. Pull and start last-good on boot.
- **Prod host count:** one prod host means an outage if it dies. Check the Auto Scaling group size.
- **First-build Lambda error:** IAM needs time to apply. Add `time_sleep` in Terraform.

## The individual project (what I must deliver)

Build the same system alone, in **my own private repo and AWS account, in one week**, and be able to explain every part. Don't copy the team repos: rebuild each part, understand why it's there, and improve it where possible.

### Day-one setup choices
- **Region (my build):** eu-north-1 in account 712592479971 (profile `default`). The account is locked to that Region, so it differs from the team's eu-west-3.
- **One private repo:** app in `app/`, infra in `infra/`, one Jenkinsfile. Add a path filter so every commit doesn't run the full pipeline.
- **Domain:** my `yoriyori.buzz` hosted zone in Route 53 for Jenkins, Nexus, SonarQube and the app.
- **Cost:** set an AWS Budget alarm on day one; `terraform destroy` when stopping for the night.
- **Terraform state:** S3 backend with locking, never local state in the repo.

### Mandatory deliverables

| Deliverable | Team starting point | Do better |
|---|---|---|
| Private GitHub repo | Two team repos | One repo, branch protection on `main`, PRs even when working alone |
| End-to-end architecture diagram | Eli's PNG | Draw my own; it must match what Terraform builds |
| Reproducible Terraform | Infra repo | Remote state, modules per layer, `time_sleep` for the Lambda IAM delay |
| Jenkins DevSecOps pipeline | App Jenkinsfile | JCasC so a rebuild needs no clicking |
| Separate staging and prod | Per-environment hosts and roles | Prove staging's role can't touch prod secrets |
| Secure credential management | Secrets Manager, SSM, Jenkins credentials | Jenkins reads its Nexus login from Secrets Manager |
| Security gates + failed-build evidence | OWASP, SonarQube, tests, coverage | Screenshot one failed build per gate; consider Trivy image scanning |
| Versioned artifacts and traceability | Release ID, digest, `release.json`, allow once | Add the release ID as an image label (visible in `docker inspect`) |
| Deploy and automated rollback demo | Run A / Run B | Also fix rollback after a rebuild |
| Monitoring and alerting | New Relic (Dandayo) | Learn this first: it's the part I didn't build |
| README and runbook | Eli's docs | Write my own: rebuild, roll back, rotate secrets |

### Week plan
1. **Mon–Tue:** repo, budget alarm, S3 state, network, bastion, Jenkins with Terraform.
2. **Wed:** Nexus, SonarQube, RDS, DB-users Lambda, secrets.
3. **Thu:** pipeline up to the image in Nexus with all gates; failed-build screenshots.
4. **Fri:** staging and prod hosts, Ansible deploy, smoke test, rollback (Run A and Run B).
5. **Sat:** New Relic monitoring and an alert that fires on a failed health check.
6. **Sun:** architecture diagram, README, runbook, full destroy-and-rebuild.

At each step, write in the README why the part exists and one alternative considered. Interview-style questions will test this.
