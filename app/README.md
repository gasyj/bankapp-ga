# BankApp (application code)

A small Spring Boot REST banking API: customers, accounts, deposits, withdrawals and transfers.

## Where the code comes from

The Java code in this folder is reused from my team's BankApp repo
(CloudHight/Bankapp-Application-Repo) so I could spend my time on the DevSecOps platform.
I studied it so I can explain how it works.

What I changed or added:
- Pointed SonarQube at my project (`bankapp`) and Maven publishing at my own Nexus repos.
- Added the Maven Wrapper (`./mvnw`, Maven 3.9.16), so Jenkins and my laptop build the same way.
- Started with an empty Dependency-Check suppressions file (no CVE exceptions yet).

The Dockerfile, pipeline, infrastructure and deployment are my own work (see the rest of the repo).

## Build and run

```bash
./mvnw clean verify          # compile, run the tests, check coverage (JaCoCo, 80% minimum)
./mvnw spring-boot:run       # run locally on http://localhost:8080 (H2 in-memory database)
```

- API docs: http://localhost:8080/swagger-ui.html
- Health check: http://localhost:8080/actuator/health

## Profiles

| Profile | Database | Used for |
|---|---|---|
| `dev` (default) | H2 in memory | my laptop and the tests |
| `prod` | MySQL, schema managed by Flyway | stage and prod hosts |

In `prod` the database login comes from environment variables (`DB_URL`, `DB_USERNAME`,
`DB_PASSWORD`), never from files in Git.

## Run locally with MySQL (BANKAPPGA-43)

`docker-compose.yml` runs the app with the `prod` profile against MySQL 8.4.11 (the same version as RDS),
so you can test the real database setup on your laptop.

```bash
cp .env.example .env         # then edit .env and set your own passwords
./mvnw package               # the Dockerfile packages this jar
docker compose up --build    # MySQL first; the app starts when MySQL is healthy
```

How the passwords stay safe:
- **`.env` is git-ignored.** Only `.env.example` is committed, and it has placeholder values.
- **Compose refuses to start without `.env`** (`${VAR:?}`), so MySQL can't start with an empty password.
- **`.dockerignore` allows only the jar into the image**, so `.env` can never be copied into it.
- **The ports are bound to `127.0.0.1`**, so only your laptop can reach MySQL and the app.
- **The secret scan in Jenkins** fails the build if a real password is committed by mistake.

Stop with `docker compose down`. Add `-v` to delete the database volume too.
Stage and prod don't use Compose: their passwords come from AWS Secrets Manager at deploy time.
