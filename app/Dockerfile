# BANKAPPGA-13: Docker image for the BankApp.
# Two stages: the first builds the jar, the second only runs it.
# The final image has no compiler, no Maven and no source code: smaller, and less to attack.

# ---------- Stage 1: build the jar ----------
# Full JDK (needed to compile). Exact version pinned, never "latest".
FROM eclipse-temurin:17.0.21.1_2-jdk-noble AS build
WORKDIR /build

# Copy only the build files first and download the dependencies.
# Docker caches this layer, so changing my Java code doesn't re-download everything.
COPY mvnw pom.xml ./
COPY .mvn .mvn
RUN chmod +x mvnw && ./mvnw -B -q dependency:go-offline

# Now copy the code and build the jar.
# Tests are skipped here because the pipeline already ran them in its own stage.
COPY src src
RUN ./mvnw -B -q -DskipTests package

# ---------- Stage 2: run the jar ----------
# Small Alpine image with only the Java runtime (JRE), pinned.
FROM eclipse-temurin:17.0.21.1_2-jre-alpine-3.24

# Labels: who made it and where the code lives (shows in "docker inspect")
LABEL org.opencontainers.image.title="bankapp" \
      org.opencontainers.image.source="https://github.com/gasyj/bankapp-ga"

# A normal user to run the app. If someone breaks into the app, they are not root.
# A fixed number (10001) so Kubernetes or Docker can check "not root" by ID.
RUN addgroup -S -g 10001 bankapp && adduser -S -D -H -u 10001 -G bankapp bankapp

WORKDIR /app
COPY --from=build --chown=bankapp:bankapp /build/target/bankapp.jar bankapp.jar
USER 10001

# Run with the prod profile by default (MySQL); the database login comes from env vars at run time.
ENV SPRING_PROFILES_ACTIVE=prod
EXPOSE 8080

# Docker checks the app's health endpoint every 30 seconds and marks the container unhealthy if it fails.
# start-period gives Spring Boot time to start first.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -q -O /dev/null http://localhost:8080/actuator/health || exit 1

# Exec form (a JSON list) so Java is process 1 and gets the stop signal for a clean shutdown.
# MaxRAMPercentage lets Java use 75% of the container's memory limit.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/bankapp.jar"]
