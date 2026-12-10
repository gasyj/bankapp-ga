// BankApp CI/CD pipeline (BANKAPPGA-63 / 44).
// Jenkins clones this repo with a read-only deploy key, then:
//   Checkout -> Secret scan -> Build and test -> SonarQube analysis -> Quality gate
//   -> Dependency-Check (libraries) -> Docker build -> Trivy (image)
// Each security gate stops the build on a High or Critical vulnerability.
// Gates and exceptions: app/security/SECURITY-EXCEPTIONS.md
// Next steps will add: push to Nexus, deploy.

pipeline {
    agent any

    options {
        timestamps()                                    // time on every log line
        disableConcurrentBuilds()                       // one build at a time
        buildDiscarder(logRotator(numToKeepStr: '20'))  // keep the last 20 builds
        timeout(time: 60, unit: 'MINUTES')              // never hang forever (first NVD download each day is slow)
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    // Short commit ID, used later to tag the image so every build is traceable
                    env.GIT_SHORT = sh(returnStdout: true, script: 'git rev-parse --short=7 HEAD').trim()
                }
                echo "Building commit ${env.GIT_SHORT}"
            }
        }

        stage('Secret scan') {
            steps {
                // Fails the build if a password, key or token has been committed to the repo.
                // Runs first, before anything is built or pushed. Needs no vulnerability database.
                sh 'trivy fs --scanners secret --no-progress --exit-code 1 .'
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
                    sh 'docker build -t bankapp:$GIT_SHORT .'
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
    }

    post {
        always {
            cleanWs()   // empty the workspace so nothing is left on the Jenkins disk
        }
    }
}
