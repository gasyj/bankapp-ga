// BankApp CI/CD pipeline (BANKAPPGA-63 / 44 / 56 / 45 / 46).
// Jenkins clones this repo with a read-only deploy key, then:
//   Checkout -> Secret scan -> Build and test -> SonarQube analysis -> Quality gate
//   -> Dependency-Check (libraries) -> Docker build -> Trivy (image) -> Publish release
//   -> Deploy to stage -> Approve prod (main only) -> Deploy to prod (main only)
// Each security gate stops the build on a High or Critical vulnerability.
// Gates and exceptions: app/security/SECURITY-EXCEPTIONS.md
// Only a build that passes every gate is published to Nexus, with a unique release ID,
// its image digest and a release.json that says exactly what's in it.
// Deploys go by digest through the Ansible server (SSM); each is smoke-tested and
// rolls back automatically to the last healthy release if it fails.

pipeline {
    agent any

    options {
        timestamps()                                    // time on every log line
        disableConcurrentBuilds()                       // one build at a time
        buildDiscarder(logRotator(numToKeepStr: '20'))  // keep the last 20 builds
        timeout(time: 90, unit: 'MINUTES')              // never hang forever (first NVD download each day + prod approval wait)
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    // Short commit ID, used later to tag the image so every build is traceable
                    env.GIT_SHORT = sh(returnStdout: true, script: 'git rev-parse --short=7 HEAD').trim()
                    env.GIT_FULL  = sh(returnStdout: true, script: 'git rev-parse HEAD').trim()

                    // BANKAPPGA-56: a unique release ID for this build, e.g. 1.0.0-20261210T221500Z-abc1234
                    //   version from pom.xml + build time (UTC) + commit.
                    // The time makes it unique even if the same commit is built twice
                    // (Jenkins' build number restarts at 1 after every rebuild, so it can't be used).
                    // The T and Z stop Maven mistaking it for a SNAPSHOT timestamp.
                    def base = sh(returnStdout: true,
                        script: "sed -n 's#.*<version>\\(.*\\)-SNAPSHOT</version>.*#\\1#p' app/pom.xml | head -1").trim()
                    def stamp = sh(returnStdout: true, script: 'date -u +%Y%m%dT%H%M%SZ').trim()
                    env.RELEASE_ID = "${base}-${stamp}-${env.GIT_SHORT}"
                    currentBuild.displayName = "#${env.BUILD_NUMBER} ${env.RELEASE_ID}"   // shows in the build list
                }
                echo "Building commit ${env.GIT_SHORT} as release ${env.RELEASE_ID}"
            }
        }

        stage('Secret scan') {
            steps {
                // Fails the build if a password, key or token has been committed to the repo.
                // Runs first, before anything is built or pushed. Needs no vulnerability database.
                // --offline-scan: don't look up pom.xml parents on Maven Central. A secret scan needs no
                // network, and build #1 on 11 Dec failed here on a Maven Central 429 (rate limit).
                sh 'trivy fs --scanners secret --offline-scan --no-progress --exit-code 1 .'
            }
        }

        stage('Build and test') {
            steps {
                dir('app') {
                    // Compiles, runs the 26 tests and checks coverage (JaCoCo, 80% of lines)
                    sh './mvnw -B clean verify'
                }
            }
            post {
                always {
                    junit 'app/target/surefire-reports/*.xml'   // test results show in Jenkins
                }
            }
        }

        stage('SonarQube analysis') {
            steps {
                dir('app') {
                    // withSonarQubeEnv gives Maven the SonarQube address and token (from Secrets Manager)
                    withSonarQubeEnv('sonarqube') {
                        sh './mvnw -B sonar:sonar'
                    }
                }
            }
        }

        stage('Quality gate') {
            steps {
                // Waits for SonarQube's webhook; fails the build if the gate fails
                timeout(time: 5, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }

        stage('Dependency-Check') {
            steps {
                dir('app') {
                    // Checks every library in pom.xml against the NVD vulnerability database.
                    // Fails on CVSS 7 or more (set in pom.xml), unless an exception in
                    // security/dependency-check-suppressions.xml covers it and hasn't expired.
                    // The NVD key comes from Secrets Manager and is hidden in the log.
                    withCredentials([string(credentialsId: 'bankapp-nvd-api-key', variable: 'NVD_API_KEY')]) {
                        sh './mvnw -B dependency-check:check'
                    }
                }
            }
            post {
                always {
                    // Keep the report even when the gate fails
                    archiveArtifacts artifacts: 'app/target/dependency-check-report.*', allowEmptyArchive: true
                }
            }
        }

        stage('Docker build') {
            steps {
                dir('app') {
                    // Packages the jar that was just tested and scanned (see app/Dockerfile).
                    // Tagged with the commit ID, so every image traces back to its exact code.
                    // The labels put the release ID and commit inside the image (docker inspect shows them).
                    sh '''
                        docker build \
                          --label org.opencontainers.image.version="$RELEASE_ID" \
                          --label org.opencontainers.image.revision="$GIT_FULL" \
                          -t bankapp:$GIT_SHORT .
                    '''
                }
            }
        }

        stage('Trivy image scan') {
            steps {
                sh '''
                    # /tmp on Amazon Linux is a small RAM disk (1.9 GB) and Trivy's Java DB download
                    # doesn't fit. Use a folder in the workspace (on the real disk) instead.
                    export TMPDIR="$WORKSPACE/.trivy-tmp"
                    mkdir -p "$TMPDIR" reports
                    # 1. Full report of everything found (never fails), saved for Jenkins
                    trivy image --no-progress --scanners vuln --format json --output reports/trivy-image.json bankapp:$GIT_SHORT
                    trivy convert --format table --output reports/trivy-image.txt reports/trivy-image.json

                    # 2. The gate: fail on HIGH or CRITICAL that have a fix, unless an
                    #    unexpired exception in app/.trivyignore.yaml covers it
                    trivy image --no-progress --scanners vuln --skip-db-update --skip-java-db-update \
                      --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 \
                      --ignorefile app/.trivyignore.yaml bankapp:$GIT_SHORT
                '''
            }
            post {
                always {
                    archiveArtifacts artifacts: 'reports/trivy-image.*', allowEmptyArchive: true
                }
            }
        }

        stage('Publish release') {
            // BANKAPPGA-56. Only reached if every gate above passed.
            // Both Nexus repos are ALLOW_ONCE: a release ID can never be overwritten.
            steps {
                withCredentials([usernamePassword(credentialsId: 'bankapp-nexus-jenkins',
                                                  usernameVariable: 'NEXUS_USR', passwordVariable: 'NEXUS_PSW')]) {
                    sh '''
                        IMAGE="$NEXUS_REGISTRY/bankapp/bankapp:$RELEASE_ID"

                        # 1. Push the exact image Trivy just scanned. Never a "latest" tag.
                        echo "$NEXUS_PSW" | docker login -u "$NEXUS_USR" --password-stdin "$NEXUS_REGISTRY"
                        docker tag bankapp:$GIT_SHORT "$IMAGE"
                        docker push "$IMAGE"
                        docker logout "$NEXUS_REGISTRY"

                        # 2. The digest: a fingerprint of the image's contents. Deploys will use this,
                        #    so stage and prod are guaranteed to run byte-for-byte the same image.
                        DIGEST_REF=$(docker inspect --format '{{index .RepoDigests 0}}' "$IMAGE")
                        DIGEST=${DIGEST_REF#*@}
                        case "$DIGEST" in
                          sha256:*) echo "Image digest: $DIGEST" ;;
                          *) echo "ERROR: could not read the image digest after the push"; exit 1 ;;
                        esac

                        # 3. release.json: what this release is, and where it came from
                        jq -n \
                          --arg id "$RELEASE_ID" --arg commit "$GIT_FULL" --arg branch "$GIT_BRANCH" \
                          --arg jar_sha "$(sha256sum app/target/bankapp.jar | cut -d' ' -f1)" \
                          --arg image "$IMAGE" --arg digest "$DIGEST" --arg ref "$DIGEST_REF" \
                          --arg build "$BUILD_URL" --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                          '{release_id: $id,
                            git: {commit: $commit, branch: $branch},
                            jar: {group: "com.motivalogic", artifact: "bankapp", version: $id, sha256: $jar_sha},
                            image: {tag: $image, digest: $digest, deploy_reference: $ref},
                            built_by: $build, built_at: $time}' > release.json
                        cat release.json
                    '''
                }

                // 4. Upload the tested jar and release.json to Nexus (bankapp-releases).
                //    The Maven settings file has no password: the plugin adds the Nexus login only for this step.
                configFileProvider([configFile(fileId: 'bankapp-maven-settings', variable: 'MVN_SETTINGS')]) {
                    dir('app') {
                        sh '''
                            ./mvnw -B -s "$MVN_SETTINGS" deploy:deploy-file \
                              -DrepositoryId=nexus-releases -Durl="$NEXUS_URL/repository/bankapp-releases/" \
                              -Dfile=target/bankapp.jar -DgroupId=com.motivalogic -DartifactId=bankapp \
                              -Dversion="$RELEASE_ID" -Dpackaging=jar -DgeneratePom=true \
                              -Dfiles=../release.json -Dclassifiers=release -Dtypes=json
                        '''
                    }
                }
                script {
                    // Every deploy uses the digest, never a tag (BANKAPPGA-56)
                    env.DEPLOY_REF = sh(returnStdout: true, script: 'jq -r .image.deploy_reference release.json').trim()
                }
                echo "Published release ${env.RELEASE_ID} (${env.DEPLOY_REF})"
            }
            post {
                success {
                    // Also kept in Jenkins; fingerprint lets Jenkins track this exact file
                    archiveArtifacts artifacts: 'release.json', fingerprint: true
                }
            }
        }

        stage('Deploy to stage') {
            // BANKAPPGA-14/15/45/46: Ansible pulls the digest, runs it, smoke-tests it,
            // and rolls back to the last healthy release if anything fails. Any branch can go to stage.
            steps {
                sh 'bash infra/jenkins/deploy-via-ansible.sh stage "$DEPLOY_REF"'
            }
            post {
                always {
                    junit allowEmptyResults: true, testResults: 'smoke-results/*.xml'   // smoke tests on the Test Result page
                    archiveArtifacts artifacts: 'deployment-stage.json, rollback-stage.txt', allowEmptyArchive: true
                }
                failure {
                    script {
                        if (fileExists('rollback-stage.txt')) {
                            currentBuild.description = 'ROLLED BACK on stage: ' + readFile('rollback-stage.txt').trim()
                        }
                    }
                }
            }
        }

        stage('Approve prod') {
            // Only main can go to prod, and only after a person approves.
            // No answer within 30 minutes = build aborted, prod untouched.
            when { expression { env.GIT_BRANCH == 'origin/main' } }
            steps {
                timeout(time: 30, unit: 'MINUTES') {
                    script {
                        def answer = input(
                            message: "Deploy ${env.RELEASE_ID} to PROD? It passed every gate, and stage passed health and smoke tests.",
                            ok: 'Deploy to prod', submitter: 'admin', submitterParameter: 'APPROVER')
                        env.APPROVER = (answer instanceof Map) ? answer['APPROVER'] : answer.toString()
                    }
                }
                echo "Prod deploy approved by ${env.APPROVER}"
            }
        }

        stage('Deploy to prod') {
            // The SAME digest that was verified on stage. Prod hosts are deployed one at a time.
            when { expression { env.GIT_BRANCH == 'origin/main' } }
            steps {
                sh 'bash infra/jenkins/deploy-via-ansible.sh prod "$DEPLOY_REF"'
            }
            post {
                always {
                    junit allowEmptyResults: true, testResults: 'smoke-results/*.xml'
                    archiveArtifacts artifacts: 'deployment-prod.json, rollback-prod.txt', allowEmptyArchive: true
                }
                success {
                    script { currentBuild.description = "In prod: ${env.RELEASE_ID} (approved by ${env.APPROVER})" }
                }
                failure {
                    script {
                        if (fileExists('rollback-prod.txt')) {
                            currentBuild.description = 'ROLLED BACK on prod: ' + readFile('rollback-prod.txt').trim()
                        }
                    }
                }
            }
        }
    }

    post {
        always {
            // Remove this build's images from the Jenkins disk (they're safe in Nexus)
            sh 'docker rmi -f "bankapp:$GIT_SHORT" "$NEXUS_REGISTRY/bankapp/bankapp:$RELEASE_ID" > /dev/null 2>&1 || true'
            cleanWs()   // empty the workspace so nothing is left on the Jenkins disk
        }
    }
}
