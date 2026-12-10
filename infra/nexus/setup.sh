#!/bin/bash
# Runs once on the Nexus server's first boot.
# Puts Nexus data on its own disk, starts Nexus in Docker, then sets it up through its REST API.
# Terraform fills in the values below (templatefile).
set -euo pipefail

REGION="${region}"
ADMIN_SECRET="${admin_secret}"
JENKINS_SECRET="${jenkins_secret}"
PULLER_SECRET="${puller_secret}"
ACCEPT_EULA="${accept_eula}"
NEXUS_IMAGE="sonatype/nexus3:3.98.5"   # pinned to the newest release (Dec 2026)
API="http://localhost:8081/service/rest/v1"

# 1. The data disk (/dev/sdf). Format it the first time, then mount it at /nexus-data.
#    It is a separate disk so AWS can snapshot it every day (backups).
for i in $(seq 1 30); do [ -e /dev/sdf ] && break; sleep 2; done
blkid /dev/sdf > /dev/null || mkfs.xfs /dev/sdf
mkdir -p /nexus-data
echo "UUID=$(blkid -s UUID -o value /dev/sdf) /nexus-data xfs defaults,nofail 0 2" >> /etc/fstab
mount -a
chown -R 200:200 /nexus-data   # Nexus runs as user 200 inside the container

# 2. Start Nexus. 8081 = UI, API and Maven; 8082 = Docker registry.
#    Memory is capped so it fits the 4 GB server.
systemctl enable --now docker
docker run -d --name nexus --restart unless-stopped -p 8081:8081 -p 8082:8082 \
  -e INSTALL4J_ADD_VM_PARAMS="-Xms1g -Xmx1g -XX:MaxDirectMemorySize=1g -Djava.util.prefs.userRoot=/nexus-data/javaprefs" \
  -v /nexus-data:/nexus-data \
  "$NEXUS_IMAGE"

# 3. Wait until Nexus is ready (checks every 10 seconds, up to 10 minutes)
for i in $(seq 1 60); do
  curl -fs -o /dev/null "$API/status/writable" && break
  sleep 10
done
echo "Nexus is up"

# Only a brand-new Nexus has the first-time password file. If it's missing, this disk
# was already set up (for example restored from a snapshot), so don't set it up twice.
for i in $(seq 1 30); do [ -s /nexus-data/admin.password ] && break; sleep 5; done
if [ ! -s /nexus-data/admin.password ]; then
  echo "Nexus is already set up - nothing to do"
  exit 0
fi

# 4. Replace the first-boot admin password with my own random one, saved in Secrets Manager
FIRST_PASS=$(cat /nexus-data/admin.password)
ADMIN_PASS=$(openssl rand -hex 16)
# The new password goes in through stdin (@-), so it never shows in the process list (ps)
printf '%s' "$ADMIN_PASS" | curl -fsS -u "admin:$FIRST_PASS" -X PUT -H "Content-Type: text/plain" \
  --data-binary @- "$API/security/users/admin/change-password"
unset FIRST_PASS
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$ADMIN_SECRET" \
  --secret-string "$(jq -cn --arg p "$ADMIN_PASS" '{username:"admin", password:$p}')" > /dev/null
echo "admin password changed and saved (not shown)"

# nx METHOD PATH [JSON] -> calls the Nexus API as admin
nx() {
  curl -fsS -u "admin:$ADMIN_PASS" -X "$1" -H "Content-Type: application/json" "$API$2" $${3:+--data "$3"}
}

# 5. The licence (EULA). Community Edition blocks uploads until an admin accepts it.
#    Only accepted if I set nexus_accept_eula = true in Terraform.
if [ "$ACCEPT_EULA" = "true" ]; then
  nx POST /system/eula "$(nx GET /system/eula | jq -c '.accepted = true')"
  echo "EULA accepted (nexus_accept_eula = true)"
else
  echo "EULA NOT accepted - uploads stay blocked until nexus_accept_eula = true"
fi

# 6. No anonymous access: you must log in to see or download anything
nx PUT /security/anonymous '{"enabled": false, "userId": "anonymous", "realmName": "NexusAuthorizingRealm"}' > /dev/null
echo "anonymous access off"

# 7. Let Docker clients log in (adds the Docker token realm to the active ones)
nx PUT /security/realms/active "$(nx GET /security/realms/active | jq -c '. + ["DockerToken"] | unique')"

# 8. Repositories
#    bankapp-releases:  finished app versions. ALLOW_ONCE = a version can never be overwritten.
#    bankapp-snapshots: work-in-progress builds, can be overwritten.
#    bankapp-docker:    Docker images on port 8082. ALLOW_ONCE = an image tag can never be replaced.
nx POST /repositories/maven/hosted '{"name":"bankapp-releases","online":true,
  "storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW_ONCE"},
  "maven":{"versionPolicy":"RELEASE","layoutPolicy":"STRICT"}}'
nx POST /repositories/maven/hosted '{"name":"bankapp-snapshots","online":true,
  "storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW"},
  "maven":{"versionPolicy":"SNAPSHOT","layoutPolicy":"STRICT"}}'
nx POST /repositories/docker/hosted '{"name":"bankapp-docker","online":true,
  "storage":{"blobStoreName":"default","strictContentTypeValidation":true,"writePolicy":"ALLOW_ONCE"},
  "docker":{"v1Enabled":false,"forceBasicAuth":true,"httpPort":8082}}'
echo "repositories created"

# 9. Roles: what each user may do (least privilege, no delete for anyone but admin)
#    publisher = Jenkins: read and upload to the three repos
#    puller    = app hosts: only read Docker images
PUB=$(for r in maven2-bankapp-releases maven2-bankapp-snapshots docker-bankapp-docker; do
        for a in browse read add edit; do echo "nx-repository-view-$r-$a"; done; done | jq -R . | jq -sc .)
nx POST /security/roles "$(jq -cn --argjson p "$PUB" '{id:"bankapp-publisher", name:"bankapp-publisher",
  description:"Jenkins: upload builds and images", privileges:$p, roles:[]}')" > /dev/null
nx POST /security/roles '{"id":"bankapp-puller","name":"bankapp-puller","description":"App hosts: pull images only",
  "privileges":["nx-repository-view-docker-bankapp-docker-browse","nx-repository-view-docker-bankapp-docker-read"],"roles":[]}' > /dev/null
echo "roles created"

# 10. Service users with random passwords, saved in Secrets Manager.
#     The Jenkins secret holds only the password; its username is a tag on the secret.
make_user() { # make_user ID ROLE
  local pass; pass=$(openssl rand -hex 16)
  nx POST /security/users "$(jq -cn --arg u "$1" --arg p "$pass" --arg r "$2" '{userId:$u, firstName:$u,
    lastName:"service", emailAddress:($u + "@bankapp.local"), password:$p, status:"active", roles:[$r]}')" > /dev/null
  echo "$pass"
}
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$JENKINS_SECRET" \
  --secret-string "$(make_user jenkins bankapp-publisher)" > /dev/null
aws secretsmanager put-secret-value --region "$REGION" --secret-id "$PULLER_SECRET" \
  --secret-string "$(jq -cn --arg p "$(make_user puller bankapp-puller)" '{username:"puller", password:$p}')" > /dev/null
echo "service users jenkins and puller created, passwords saved (not shown)"

unset ADMIN_PASS
echo "Nexus setup finished"
