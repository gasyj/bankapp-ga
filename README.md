# BankApp: end-to-end DevSecOps project

I took a small Java banking API and built everything around it: the AWS infrastructure in Terraform, a Jenkins pipeline with security checks, and deploys with Ansible that roll themselves back if a release is broken. The app code itself is reused from my team's project (see [app/README.md](app/README.md)); the platform and pipeline are my own work.

Everything runs in AWS **eu-north-1** and is built from code. I destroy it at the end of each day to keep the cost down, so nothing is running unless I'm working on it.

More detail:
- [docs/how-it-works.md](docs/how-it-works.md): servers, pipeline, deploys and databases, with test results
- [docs/runbook.md](docs/runbook.md): build it, get into it, destroy it, cost
- [docs/decisions-and-gaps.md](docs/decisions-and-gaps.md): every design decision with its alternative, and the full list of gaps
- [PLAN.md](PLAN.md): my build plan and progress notes

## What's built

- **Network:** one VPC over two availability zones, public and private subnets, a NAT gateway in each zone, and a security group for each type of server.
- **CI/CD servers:** Jenkins, SonarQube and Nexus, all in private subnets and all set up by code when they first boot. A bastion for SSH, and SSM on every server.
- **Pipeline:** secret scan, build with 26 unit tests (80% line coverage), SonarQube quality gate, OWASP Dependency-Check, Docker build, Trivy image scan, then publish to Nexus.
- **Deploys:** Ansible deploys each release to staging and runs a smoke test. After I approve it, the same release goes to the two prod servers, one at a time. A failed deploy rolls back on its own.
- **Databases:** RDS MySQL 8.4. Staging is single-AZ, prod is Multi-AZ. AWS creates and stores the passwords.
- **Local run:** Docker Compose with MySQL, so I can run the app with the prod settings on my laptop.

## Not built yet

The [architecture diagram](docs/architecture/bankapp-architecture.png) shows the whole design. These parts aren't built yet:

- The load balancer with HTTPS and DNS (ALB, ACM, Route 53), and the GitHub webhook that depends on it. For now I start builds by hand in Jenkins.
- Monitoring and alerting.
- The Lambda that creates a limited database user for the app. Until then the app uses the database's admin login.
- A DAST scan (OWASP ZAP) against staging.
- Nexus as a proxy for Docker Hub.

## How a change gets to prod

1. I push to GitHub and start the `bankapp` job in Jenkins.
2. Jenkins clones the repo with a read-only deploy key and gives the build a **release ID**: the version from `pom.xml`, the build time and the commit, for example `1.0.0-20261214T140503Z-6471667`.
3. The checks run, cheapest first: secret scan, build and tests, SonarQube, Dependency-Check, Docker build, Trivy. If any of them fails, the build stops and nothing is published.
4. The image goes to Nexus, tagged with the release ID. Nexus won't let a release be overwritten. Jenkins writes the image **digest** (`sha256:...`), the commit and the JAR's checksum into `release.json`.
5. Jenkins asks the Ansible server to deploy that digest to staging. It does this through **SSM Run Command**, so Jenkins holds no SSH key and no port is open between them.
6. On the staging server, Ansible pulls the image by digest. The server reads its own database password using its IAM role, the container starts, and Ansible waits for the health check and runs an 8-step smoke test. If they pass, this release becomes **last-good**. If not, Ansible puts last-good back and the build goes red.
7. Only builds of `main` can go any further. An admin has 30 minutes to approve the prod deploy.
8. The same digest goes to prod, one server at a time. If the first one fails, the second isn't touched.

The release ID is the name people use. The digest is what actually gets deployed, because it can only ever mean one exact image.

## What I tested

| Test | Result |
|---|---|
| Security gates | A demo branch with a known-vulnerable library (commons-text 1.9, Text4Shell) was stopped by Dependency-Check. Earlier builds failed on 12 HIGH Alpine packages until I fixed them. |
| Good release to prod (Run A, 13 Dec) | Staging, approval, then both prod servers one after the other, all with the same digest. |
| Broken release (Run B, 13 Dec) | I changed the app's port to 9090 on a demo branch. It passed every check, failed its health check on staging after 5 min 19 s, and was rolled back 26 s later. Smoke test 8/8, prod untouched. |
| Staging can't reach prod (11 Dec) | From a staging server, reading prod's database secret was denied by IAM, and connecting to the prod database timed out at the security group. |
| Prod database failover (14 Dec) | I forced a failover. The app was answering again after about 23 s and the smoke test passed 8/8. |
| Container restart (14 Dec) | After a restart the container came back healthy in about 23 s without anyone touching it. |
| Local run with Compose (14 Dec) | The app ran against MySQL 8.4 with the prod profile, hardened, and passed the smoke test 8/8. |

## Repository layout

```
app/              the BankApp code, Dockerfile, docker-compose.yml, security exceptions
infra/bootstrap/  one-off Terraform for the S3 bucket that holds Terraform state
infra/terraform/  the main stack: network, servers, databases, IAM, secrets
infra/jenkins/    Jenkins first-boot script, plugins, JCasC config, deploy script
infra/sonarqube/  SonarQube first-boot script
infra/nexus/      Nexus first-boot script
infra/ansible/    playbooks, dynamic inventory and the smoke test
docs/             architecture diagram, how it works, runbook, decisions
Jenkinsfile       the pipeline
```

## Running it

I need Terraform 1.15, the AWS CLI v2 with my `default` profile, and an SSH key at `~/.ssh/bankapp`.

```bash
# once per account: the bucket that stores Terraform state
cd infra/bootstrap && terraform init && terraform apply

# the platform (about 20-30 minutes, 128 resources)
cd infra/terraform
terraform init
terraform plan -out=tfplan
terraform apply tfplan

# end of the day: turn off prod's deletion protection, then destroy
terraform apply -var prod_db_deletion_protection=false
terraform destroy
```

The full steps, including how I open Jenkins through an SSM tunnel and how I check nothing billable is left, are in [docs/runbook.md](docs/runbook.md).

## Main decisions

| What I chose | Why | Main alternative |
|---|---|---|
| Terraform written by hand, no community modules | I wanted to understand every resource | `terraform-aws-modules` |
| Jenkins set up by code (JCasC) | It's rebuilt every day and has to come back the same | Backing up the Jenkins home folder |
| Nexus with allow-once, and deploys by digest | Prod runs exactly what was tested | Deploying a tag like `latest` |
| Both Dependency-Check and Trivy | One sees the Java libraries, the other sees the whole image | Trivy on its own |
| Jenkins runs Ansible through SSM | No SSH key in Jenkins, and AWS logs every command | An SSH key stored in Jenkins |
| Roll back to last-good | It's only saved after a release passes, so it always works | Rolling back to "the previous image" |
| Separate database, secret and IAM role per environment | A mistake on staging can't reach prod | One database with two schemas |
| AWS creates the database password | It's never in my code or the Terraform state | `random_password` in Terraform |
| Prod Multi-AZ, staging single-AZ | Prod survives losing a zone; staging doesn't need to | Multi-AZ for both, at double the cost |
| Region eu-north-1 | My account only allows one region (eu-west-1 was tested and denied). The brief used Paris | None: it's a hard limit on the account |

Every other decision is in [docs/decisions-and-gaps.md](docs/decisions-and-gaps.md).

## Known gaps

These are the main ones. The full list is in [docs/decisions-and-gaps.md](docs/decisions-and-gaps.md).

- **The app has no authentication.** The team's code had none, so anyone who can reach the API can use it. This is the biggest gap; the fix is Spring Security with OAuth2/OIDC.
- No load balancer or HTTPS yet, so builds are started by hand.
- The app logs in to the database with the admin user.
- No DAST: nothing attacks the running app before prod.
- A broken release takes up to 5 minutes to be noticed, and staging is down while it waits. Blue/green deploys would fix that.
- Restoring the database from a backup is written down but not practised yet.
- My laptop uses a long-lived AWS access key. Short-lived credentials (`aws login` or SSO) would be better.
- Branch protection on `main` is only advisory, because GitHub Free doesn't enforce it on private repos. I still work through pull requests.
