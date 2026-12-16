# How it works

The detail behind the [README](../README.md): the servers, the pipeline, the deploys and the databases, with the tests I ran on each part.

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
`@sha256:0773f3de...` as uid 10001 with a read-only filesystem, all capabilities dropped and `no-new-privileges`;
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
| Run A, 13 Dec (`bankapp` #1) | Release `1.0.0-20261213T214950Z-d21f8bd` to stage, approved by admin, then the **same digest** `sha256:56d7192b...` to both prod hosts, one after the other (host 2 started at 22:18:07, after host 1 passed at 22:18:03) |
| Run B, 13 Dec (demo branch, never merged) | `server.port: 9090` in the prod config passed every gate but failed health on stage. FAILED after 5 min 19 s, ROLLED_BACK to `56d7192b...` 26 s later with 8/8 smoke tests; `last-good` unchanged; prod untouched |

Run B used a branch so that a broken release never went into `main`. The rollback code is the same in both jobs.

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

## Security controls

| Control | Where |
|---|---|
| Remote state: encrypted, versioned, HTTPS-only, locked | `infra/bootstrap`, `versions.tf` |
| No secrets or personal data in the repo | `.gitignore` (state, tfvars, keys, `.env`); admin IP in git-ignored `terraform.tfvars` |
| Default security group has no rules (CIS) | `vpc.tf` |
| No automatic public IPs, even in public subnets | `subnets.tf` |
| Only the bastion (22, from my IP) accepts internet traffic. The ALB rules (80/443) are written but the ALB isn't built yet | `security_groups.tf` |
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
