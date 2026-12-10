// BankApp CI/CD pipeline (BANKAPPGA-63 / 44).
// Jenkins clones this repo with a read-only deploy key, then:
//   Checkout -> Build and test -> SonarQube analysis -> Quality gate
// Next steps will add: Dependency-Check, Docker build, Trivy scan, push to Nexus, deploy.

pipeline {
    agent any

    options {
        timestamps()                                    // time on every log line
        disableConcurrentBuilds()                       // one build at a time
        buildDiscarder(logRotator(numToKeepStr: '20'))  // keep the last 20 builds
        timeout(time: 30, unit: 'MINUTES')              // never hang forever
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
    }

    post {
        always {
            cleanWs()   // empty the workspace so nothing is left on the Jenkins disk
        }
    }
}
