#!/bin/bash
# Runs once on the Jenkins server's first boot (after the packages are installed).
# Terraform fills in the region and secret name (templatefile).
set -euo pipefail

REGION="${region}"
SECRET_ID="${secret_id}"
PLUGIN_MANAGER_VERSION="2.13.2"

# 1. Make a random admin password and save it in Secrets Manager.
#    It is never printed, and never in Terraform code or state.
PASS=$(openssl rand -hex 16)   # 32 random characters
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$SECRET_ID" \
  --secret-string "$(jq -cn --arg p "$PASS" '{username:"admin", password:$p}')" > /dev/null
echo "JENKINS_ADMIN_PASSWORD=$PASS" > /etc/jenkins-admin.env
chmod 600 /etc/jenkins-admin.env
unset PASS
echo "admin password saved in Secrets Manager (not shown)"

# 2. Install the plugins from plugins.txt with Jenkins' own plugin tool
curl -fsSL -o /opt/jenkins-plugin-manager.jar \
  "https://github.com/jenkinsci/plugin-installation-manager-tool/releases/download/$PLUGIN_MANAGER_VERSION/jenkins-plugin-manager-$PLUGIN_MANAGER_VERSION.jar"
java -jar /opt/jenkins-plugin-manager.jar \
  --war /usr/share/java/jenkins.war \
  --plugin-download-directory /var/lib/jenkins/plugins \
  --plugin-file /var/lib/jenkins/plugins.txt
chown -R jenkins:jenkins /var/lib/jenkins

# 3. Install Trivy (image scanner), pinned, and check the download against Trivy's published checksum
TRIVY_VERSION="0.77.0"
TRIVY_RPM="trivy_$${TRIVY_VERSION}_Linux-64bit.rpm"
TRIVY_URL="https://github.com/aquasecurity/trivy/releases/download/v$TRIVY_VERSION"
cd /tmp
curl -fsSLO "$TRIVY_URL/$TRIVY_RPM"
curl -fsSL "$TRIVY_URL/trivy_$${TRIVY_VERSION}_checksums.txt" | grep " $TRIVY_RPM$" | sha256sum -c -
rpm -i "$TRIVY_RPM"
trivy --version | head -1

# 4. Let Jenkins build Docker images
systemctl enable --now docker
usermod -aG docker jenkins

# 5. Start Jenkins
systemctl daemon-reload
systemctl enable --now jenkins
echo "Jenkins started"
