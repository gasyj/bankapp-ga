#!/bin/bash
# Runs once on the SonarQube server's first boot.
# Starts SonarQube and its database in Docker, then sets SonarQube up through its API,
# so nothing has to be clicked after a rebuild.
# Terraform fills in the values below (templatefile).
set -euo pipefail

REGION="${region}"
ADMIN_SECRET="${admin_secret}"
TOKEN_SECRET="${token_secret}"
JENKINS_IP="${jenkins_ip}"
JENKINS_WEBHOOK="http://$JENKINS_IP:8080/sonarqube-webhook/"
SONAR_IMAGE="sonarqube:community"
DB_IMAGE="postgres:16-alpine"
API="http://localhost:9000/api"

# 1. Settings SonarQube's search engine (Elasticsearch) needs from Linux
sysctl --system > /dev/null

# 2. Start Docker
systemctl enable --now docker

# 3. A random password for the database. It only lives on this server.
DB_PASS=$(openssl rand -hex 16)

# 4. Run the database and SonarQube as containers on their own Docker network.
#    Data goes in Docker volumes; --restart brings them back after a reboot.
docker network create sonar
docker run -d --name sonar-db --network sonar --restart unless-stopped \
  -e POSTGRES_USER=sonar -e POSTGRES_PASSWORD="$DB_PASS" -e POSTGRES_DB=sonar \
  -v sonar-db:/var/lib/postgresql/data \
  "$DB_IMAGE"
docker run -d --name sonarqube --network sonar --restart unless-stopped -p 9000:9000 \
  --ulimit nofile=131072:131072 \
  -e SONAR_JDBC_URL=jdbc:postgresql://sonar-db:5432/sonar \
  -e SONAR_JDBC_USERNAME=sonar -e SONAR_JDBC_PASSWORD="$DB_PASS" \
  -v sonar-data:/opt/sonarqube/data -v sonar-extensions:/opt/sonarqube/extensions -v sonar-logs:/opt/sonarqube/logs \
  "$SONAR_IMAGE"
unset DB_PASS

# 5. Wait until SonarQube is up (checks every 10 seconds, up to 10 minutes)
for i in $(seq 1 60); do
  [ "$(curl -s "$API/system/status" | jq -r .status 2>/dev/null)" = "UP" ] && break
  sleep 10
done
echo "SonarQube is up"

# 6. Replace the default admin/admin password with a random one and save it in Secrets Manager.
#    SonarQube wants upper and lower case, a number and a symbol.
ADMIN_PASS="Sq-$(openssl rand -hex 14)A9"
curl -fsS -u admin:admin -X POST "$API/users/change_password" \
  --data-urlencode login=admin --data-urlencode previousPassword=admin --data-urlencode password="$ADMIN_PASS"
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$ADMIN_SECRET" \
  --secret-string "$(jq -cn --arg p "$ADMIN_PASS" '{username:"admin", password:$p}')" > /dev/null
echo "admin password changed and saved (not shown)"

# api METHOD PATH [form fields...] -> calls the SonarQube API as admin
api() {
  local method=$1 path=$2; shift 2
  curl -fsS -u "admin:$ADMIN_PASS" -X "$method" "$API$path" "$@"
}

# 7. The BankApp project. Private, so only users given access can see the code and its issues.
#    New projects are private by default too.
api POST /projects/update_default_visibility -d projectVisibility=private > /dev/null
api POST /projects/create -d project=bankapp -d name=BankApp -d visibility=private > /dev/null
echo "project bankapp created"

# 8. A token that can ONLY analyse the bankapp project. Jenkins reads it from Secrets Manager.
TOKEN=$(api POST /user_tokens/generate -d name=jenkins -d type=PROJECT_ANALYSIS_TOKEN -d projectKey=bankapp | jq -r .token)
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$TOKEN_SECRET" --secret-string "$TOKEN" > /dev/null
unset TOKEN
echo "Jenkins token saved (not shown)"

# 9. Tell Jenkins when an analysis finishes, so the pipeline can wait for the quality gate.
#    SonarQube blocks webhooks to private IPs (protection against SSRF), so I allow
#    Jenkins' IP only and keep the protection on for everything else.
api POST /settings/set -d key=sonar.validateWebhooks.allowedAddresses -d values="$JENKINS_IP" > /dev/null
api POST /webhooks/create -d name=jenkins -d url="$JENKINS_WEBHOOK" > /dev/null
echo "webhook to Jenkins created"

unset ADMIN_PASS
echo "SonarQube setup finished"
