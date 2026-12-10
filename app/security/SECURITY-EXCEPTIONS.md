# Security gates and exceptions

## The gates

The pipeline stops a release when it finds a serious vulnerability.

| Gate | Tool | Scans | Fails the build when |
|---|---|---|---|
| Dependency-Check | OWASP Dependency-Check | The Java libraries in `pom.xml` | Any vulnerability with CVSS 7.0 or more (High or Critical) |
| Image scan | Trivy | The Docker image (Alpine packages, Java runtime, libraries in the jar) | Any HIGH or CRITICAL vulnerability that has a fix |

Both reports are saved on every build, pass or fail, as Jenkins artifacts:
`dependency-check-report.html` and `trivy-image.txt` / `trivy-image.json`.

Why Trivy only fails on vulnerabilities that have a fix: if no fixed version exists yet,
failing every build would block all releases with nothing I can do about it.
Unfixed ones still show in the report so I can watch them.

## What to do when a gate fails

1. Read the report and find the library or package.
2. Fix it first: upgrade the library in `pom.xml`, or update the base image tag in the `Dockerfile`.
3. Only if there is no fix yet, or the vulnerable code is not used, ask for an exception.

## Exceptions

An exception lets one known vulnerability through for a short time. It must have:

- **One exact CVE.** Never a whole library or a wildcard.
- **A justification.** Why it is safe for now (for example, "the vulnerable function is not used").
- **An owner.** Who will fix it.
- **An approver.** Someone other than the person asking, where possible.
- **An expiry date.** At most 30 days. After that the tool ignores the exception and the build fails again.
- **A Jira ticket** to track the fix.

Where exceptions live:

| Tool | File | Expiry field |
|---|---|---|
| Dependency-Check | `app/security/dependency-check-suppressions.xml` | `until="YYYY-MM-DDZ"` |
| Trivy | `app/.trivyignore.yaml` | `expired_at: YYYY-MM-DD` |

Exceptions go through a pull request like any other change, so there is a review and a record of who approved it.

## Exception record

| CVE | Tool | Justification | Owner | Approved by | Expires | Jira |
|---|---|---|---|---|---|---|
| (none yet) | | | | | | |
