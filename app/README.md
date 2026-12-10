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
