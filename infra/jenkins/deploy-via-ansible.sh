#!/usr/bin/env bash
# BANKAPPGA-45 / 46: Jenkins deploys a release through the Ansible server with SSM Run Command.
#
# Usage (from the Jenkins workspace root):  bash infra/jenkins/deploy-via-ansible.sh <stage|prod> <deploy_reference>
#
# 1. finds the Ansible server (SSM parameter written by Terraform)
# 2. sends it the playbooks from THIS build's checkout, so the release is deployed with
#    the playbooks from the same commit (no git clone and no GitHub key on the Ansible server)
# 3. runs deploy.yml there and waits for it (30 minutes max)
# 4. prints Ansible's output, unpacks the smoke test results for Jenkins,
#    writes deployment-<env>.json, and on success updates /bankapp/<env>/last-good
#
# Why SSM and not SSH: no key to manage, no port to open, and AWS logs every command.
set -euo pipefail

ENV="$1"
REF="$2"
REGION=eu-north-1
case "$ENV" in stage|prod) ;; *) echo "ERROR: environment must be stage or prod"; exit 2 ;; esac
case "$REF" in *@sha256:*) ;; *) echo "ERROR: deploy reference must be a digest (…@sha256:…)"; exit 2 ;; esac

ANSIBLE_ID=$(aws ssm get-parameter --region $REGION --name /bankapp/ansible/instance-id --query Parameter.Value --output text)
echo "Deploying $REF to $ENV through the Ansible server $ANSIBLE_ID"

# The playbooks from this checkout, packed as text so they fit inside the command
BUNDLE=$(tar czf - -C infra/ansible ansible.cfg inventory playbooks files | base64 -w0)

# What runs on the Ansible server. Ansible's output goes to a file; the smoke results are
# printed first and then the END of the log, because SSM only returns the last 24,000 characters.
REMOTE=$(cat <<EOF
D=\$(mktemp -d /home/ec2-user/deploy-XXXXXX)
echo '$BUNDLE' | base64 -d | tar xzf - -C "\$D"
chown -R ec2-user:ec2-user "\$D"
su - ec2-user -c "cd \$D && ANSIBLE_NOCOLOR=1 ansible-playbook playbooks/deploy.yml -e target_env=$ENV -e image_ref=$REF" > "\$D/ansible.log" 2>&1
RC=\$?
echo "===SMOKE-RESULTS==="
if [ -d "\$D/smoke-results" ]; then tar czf - -C "\$D" smoke-results | base64 -w0; fi
echo
echo "===ANSIBLE-LOG==="
tail -c 18000 "\$D/ansible.log"
rm -rf "\$D"
exit \$RC
EOF
)

jq -n --arg c "$REMOTE" '{commands: [$c], executionTimeout: ["1800"]}' > ssm-params.json
CMD=$(aws ssm send-command --region $REGION --instance-ids "$ANSIBLE_ID" \
        --document-name AWS-RunShellScript --comment "bankapp deploy $ENV ${RELEASE_ID:-}" \
        --parameters file://ssm-params.json --query Command.CommandId --output text)
rm -f ssm-params.json
echo "SSM command $CMD sent; waiting for Ansible to finish (max 30 minutes)"

STATUS=Pending
for i in $(seq 1 180); do
  sleep 10
  STATUS=$(aws ssm get-command-invocation --region $REGION --command-id "$CMD" --instance-id "$ANSIBLE_ID" \
             --query Status --output text 2>/dev/null || echo Pending)
  case "$STATUS" in Pending|InProgress|Delayed) [ $((i % 6)) -eq 0 ] && echo "  still deploying ($((i / 6)) min)";; *) break;; esac
done

OUT=$(aws ssm get-command-invocation --region $REGION --command-id "$CMD" --instance-id "$ANSIBLE_ID" \
        --query StandardOutputContent --output text)

# Smoke test results for Jenkins (JUnit XML)
rm -rf smoke-results
echo "$OUT" | sed -n '/^===SMOKE-RESULTS===$/,/^===ANSIBLE-LOG===$/p' | sed '1d;$d' | tr -d '\n' | base64 -d 2>/dev/null | tar xzf - 2>/dev/null || true

echo "------------------------------ Ansible output ($ENV) ------------------------------"
echo "$OUT" | sed -n '/^===ANSIBLE-LOG===$/,$p' | sed '1d'
echo "-----------------------------------------------------------------------------------"

if [ "$STATUS" = "Success" ]; then RESULT=DEPLOYED
elif echo "$OUT" | grep -q "ROLLED BACK on"; then RESULT=ROLLED_BACK
else RESULT=FAILED; fi

# Deployment manifest (BANKAPPGA-56 evidence): what was deployed where, when, and how it ended
jq -n --arg env "$ENV" --arg ref "$REF" --arg id "${RELEASE_ID:-}" --arg commit "${GIT_FULL:-}" \
      --arg result "$RESULT" --arg cmd "$CMD" --arg build "${BUILD_URL:-}" \
      --arg approver "${APPROVER:-}" --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --arg last_good "$(aws ssm get-parameter --region $REGION --name /bankapp/$ENV/last-good --query Parameter.Value --output text)" \
      '{environment: $env, release_id: $id, git_commit: $commit, deploy_reference: $ref,
        result: $result, previous_last_good: $last_good, approved_by: $approver,
        ssm_command_id: $cmd, jenkins_build: $build, finished_at: $time}' > "deployment-$ENV.json"
cat "deployment-$ENV.json"

case "$RESULT" in
  DEPLOYED)
    aws ssm put-parameter --region $REGION --name "/bankapp/$ENV/last-good" --value "$REF" --overwrite > /dev/null
    echo "$ENV: deployed and verified. /bankapp/$ENV/last-good is now $REF"
    ;;
  ROLLED_BACK)
    echo "$OUT" | grep "ROLLED BACK on" | sed 's/^.*"msg": "//; s/"[}]*$//' > "rollback-$ENV.txt"
    echo "ROLLBACK on $ENV:"; cat "rollback-$ENV.txt"
    exit 1
    ;;
  *)
    echo "DEPLOY FAILED on $ENV (SSM status: $STATUS)"
    exit 1
    ;;
esac
