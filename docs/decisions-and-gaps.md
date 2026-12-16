# Design decisions and known gaps

Every part of the project, why I built it that way, and the main alternative I considered. Then the full list of gaps I know about.

## Decisions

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

## Known risks and gaps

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
