# Security gates and exceptions

## The gates

The pipeline stops a release when it finds a secret or a serious vulnerability.

| Gate | Tool | Scans | Fails the build when |
|---|---|---|---|
| Secret scan | Trivy (`trivy fs --scanners secret`) | Every file in the repo | A password, key or token is committed |
| Dependency-Check | OWASP Dependency-Check | The Java libraries in `pom.xml` (and JavaScript bundled inside them) | Any vulnerability with CVSS 7.0 or more (High or Critical) |
| Image scan | Trivy | The Docker image (Alpine packages, Java runtime, libraries in the jar) | Any HIGH or CRITICAL vulnerability that has a fix |

Both vulnerability reports are saved on every build, pass or fail, as Jenkins artifacts:
`dependency-check-report.html` and `trivy-image.txt` / `trivy-image.json`.

Why Trivy only fails on vulnerabilities that have a fix: if no fixed version exists yet,
failing every build would block all releases with nothing I can do about it.
Unfixed ones still show in the report so I can watch them.

## What to do when a gate fails

1. Read the report and find the library or package.
2. Fix it first: upgrade the library in `pom.xml`, or update the base image tag in the `Dockerfile`.
3. Only if there is no fix yet, the vulnerable code is not used, or it's a false positive, ask for an exception.

## Exception rules

- **One exact CVE** per entry. Never a whole library or a wildcard.
- A **justification**, an **owner** and an **approver**. The owner and approver should be different people.
  This is a solo project, so I approve my own through a reviewed pull request and note it in the register.
  In a team, the team lead would approve.
- An **expiry date**: at most **14 days for Critical** and **30 days for High**.
  After that the tool ignores the exception and the build fails again.
- No automatic renewal. To extend one, make a new request with an updated justification.
- A **Jira ticket** to track the fix.

## How to request an exception

1. Raise or link a Jira ticket with the CVE, package, severity and why it can't be fixed now.
2. Add a row to the register below with the next EX number.
3. Add the entry to the scanner's file with the same EX number and expiry date:
   - Dependency-Check: `app/security/dependency-check-suppressions.xml` (`until="YYYY-MM-DDZ"`)
   - Trivy: `app/.trivyignore.yaml` (`expired_at: YYYY-MM-DD`)
4. Open a pull request. The exception takes effect when it is reviewed and merged.

When the problem is fixed, remove the entry from the scanner file and set the register row to Closed.

## Register

| ID | CVE | Scanner | Package | Severity | Justification | Owner | Approver | Approved on | Expires on | Jira | Status |
|---|---|---|---|---|---|---|---|---|---|---|---|
| EX-001 | CVE-2026-144292 | Dependency-Check | DOMPurify 3.4.17, bundled in swagger-ui 5.36.0 (via SpringDoc) | Critical (10.0) | No fixed Swagger UI release yet (5.36.0 is the newest). Swagger UI and `/v3/api-docs` are turned off in the prod profile, so the vulnerable page is only served in dev. | Gaston | Gaston (solo project, via PR review) | 2026-12-10 | 2026-12-24 | BANKAPPGA-44, BANKAPPGA-62 | Open |
