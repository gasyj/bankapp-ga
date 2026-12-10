# BANKAPPGA-13: Docker image for the BankApp.
#
# "Build once": Jenkins builds and tests the jar first (./mvnw verify), then this file
# only packages THAT jar. So the image holds exactly the jar that was tested,
# scanned by SonarQube and uploaded to Nexus.
#
# Build (after ./mvnw package):  docker build -t bankapp .

# Small Alpine image with only the Java runtime (JRE). Exact version pinned, never "latest".
FROM eclipse-temurin:17.0.21.1_2-jre-alpine-3.24

# Labels: what this is and where the code lives (shows in "docker inspect")
LABEL org.opencontainers.image.title="bankapp" \
      org.opencontainers.image.source="https://github.com/gasyj/bankapp-ga"

# A normal user to run the app. If someone breaks into the app, they are not root.
# A fixed number (10001) so Docker or Kubernetes can check "not root" by ID.
# Also install Alpine's latest security fixes (BANKAPPGA-44: Trivy found fixed OpenSSL, busybox
# and sqlite CVEs that the base image didn't have yet). --no-cache keeps the package index out of the image.
RUN apk upgrade --no-cache \
 && addgroup -S -g 10001 bankapp && adduser -S -D -H -u 10001 -G bankapp bankapp

WORKDIR /app

# Copy the jar Jenkins built, owned by the app user (one step, no extra layer)
COPY --chown=bankapp:bankapp target/bankapp.jar bankapp.jar
USER 10001

# Prod profile by default (MySQL, no H2 console). The database login comes from env vars at run time.
ENV SPRING_PROFILES_ACTIVE=prod
EXPOSE 8080

# Docker checks the health endpoint every 30 seconds; start-period gives Spring Boot time to start.
# wget is already in Alpine, so I don't install curl (less software = fewer CVEs).
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null http://localhost:8080/actuator/health || exit 1

# Exec form (a JSON list) so Java is process 1 and gets the stop signal for a clean shutdown.
# MaxRAMPercentage lets Java use 75% of the container's memory limit.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/bankapp.jar"]
