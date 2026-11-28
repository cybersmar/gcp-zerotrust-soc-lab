cat << 'EOF' > gcp/provision-lab.sh
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.gcp.env"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "[ERROR] Missing ${ENV_FILE}. Copy .env.example to gcp/.gcp.env and populate your GCP values." >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$ENV_FILE"

# Validate required environment variables (fail fast if any are unset)
: "${GCP_PROJECT_ID:?Set GCP_PROJECT_ID in gcp/.gcp.env}"
: "${GCP_REGION:?Set GCP_REGION in gcp/.gcp.env}"
: "${GCP_ZONE:?Set GCP_ZONE in gcp/.gcp.env}"
: "${GCP_VPC_NAME:?Set GCP_VPC_NAME in gcp/.gcp.env}"
: "${WEB_VM_NAME:?Set WEB_VM_NAME in gcp/.gcp.env}"
WEB_VM_ZONE="${WEB_VM_ZONE:-$GCP_ZONE}"

log() {
  printf '\n[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$1"
}

create_firewall_if_missing() {
  local rule_name="$1"
  shift
  if gcloud compute firewall-rules describe "$rule_name" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
    echo "  -> Firewall rule '${rule_name}' already exists; skipping."
  else
    gcloud compute firewall-rules create "$rule_name" --project="$GCP_PROJECT_ID" "$@"
  fi
}

log "1/6 Enabling required GCP APIs (Compute, IAP, OS Login)..."
gcloud services enable \
  compute.googleapis.com \
  iap.googleapis.com \
  oslogin.googleapis.com \
  --project="$GCP_PROJECT_ID"

log "2/6 Provisioning Cloud Router & Cloud NAT for private outbound updates..."
if gcloud compute routers describe soc-lab-router --region="$GCP_REGION" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "  -> Cloud Router 'soc-lab-router' already exists; skipping."
else
  gcloud compute routers create soc-lab-router \
    --network="$GCP_VPC_NAME" \
    --region="$GCP_REGION" \
    --project="$GCP_PROJECT_ID"
fi

if gcloud compute routers nats describe soc-lab-nat --router=soc-lab-router --region="$GCP_REGION" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "  -> Cloud NAT 'soc-lab-nat' already exists; skipping."
else
  gcloud compute routers nats create soc-lab-nat \
    --router=soc-lab-router \
    --region="$GCP_REGION" \
    --auto-allocate-nat-external-ips \
    --nat-all-subnet-ip-ranges \
    --project="$GCP_PROJECT_ID"
fi

log "3/6 Applying 'monitored-edge' network tag to existing web server (${WEB_VM_NAME})..."
gcloud compute instances add-tags "$WEB_VM_NAME" \
  --zone="$WEB_VM_ZONE" \
  --tags=monitored-edge \
  --project="$GCP_PROJECT_ID"

log "4/6 Enforcing Zero-Trust, tag-based VPC firewall rules..."
create_firewall_if_missing allow-iap-soc-admin \
  --network="$GCP_VPC_NAME" \
  --direction=INGRESS \
  --priority=1000 \
  --action=ALLOW \
  --rules=tcp:22,tcp:8000,tcp:8088,tcp:443 \
  --source-ranges=35.235.240.0/20 \
  --target-tags=splunk-core,misp-core \
  --description="Zero-Trust IAP admin access to private SIEM and CTI nodes"

create_firewall_if_missing allow-iap-ssh-edge \
  --network="$GCP_VPC_NAME" \
  --direction=INGRESS \
  --priority=1000 \
  --action=ALLOW \
  --rules=tcp:22 \
  --source-ranges=35.235.240.0/20 \
  --target-tags=monitored-edge \
  --description="Zero-Trust IAP SSH access to monitored web server"

create_firewall_if_missing allow-edge-to-splunk-9997 \
  --network="$GCP_VPC_NAME" \
  --direction=INGRESS \
  --priority=1000 \
  --action=ALLOW \
  --rules=tcp:9997 \
  --source-tags=monitored-edge \
  --target-tags=splunk-core \
  --description="Allow Splunk Universal Forwarder mTLS traffic from edge to SIEM"

create_firewall_if_missing allow-splunk-to-misp-443 \
  --network="$GCP_VPC_NAME" \
  --direction=INGRESS \
  --priority=1000 \
  --action=ALLOW \
  --rules=tcp:443 \
  --source-tags=splunk-core \
  --target-tags=misp-core \
  --description="Allow MISP42 Splunk integration to query MISP API"

log "5/6 Creating nightly auto-stop schedule for MISP VM (Europe/Lisbon)..."
if gcloud compute resource-policies describe misp-study-schedule --region="$GCP_REGION" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "  -> Instance schedule 'misp-study-schedule' already exists; skipping."
else
  gcloud compute resource-policies create instance-schedule misp-study-schedule \
    --region="$GCP_REGION" \
    --description="Auto-stop MISP VM nightly to preserve GCP trial credits" \
    --vm-stop-schedule="30 23 * * *" \
    --timezone="Europe/Lisbon" \
    --end-date="2027-01-11T23:59:59Z" \
    --project="$GCP_PROJECT_ID"
fi

PROJECT_NUMBER="$(gcloud projects describe "$GCP_PROJECT_ID" --format='value(projectNumber)')"
gcloud projects add-iam-policy-binding "$GCP_PROJECT_ID" \
  --member="serviceAccount:service-${PROJECT_NUMBER}@compute-system.iam.gserviceaccount.com" \
  --role="roles/compute.instanceAdmin.v1" \
  --quiet >/dev/null

log "6/6 Provisioning private, Shielded Rocky Linux 9 VMs (no public IPs)..."
if gcloud compute instances describe splunk-core --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "  -> VM 'splunk-core' already exists; skipping."
else
  gcloud compute instances create splunk-core \
    --zone="$GCP_ZONE" \
    --machine-type=e2-standard-4 \
    --network="$GCP_VPC_NAME" \
    --no-address \
    --image-family=rocky-linux-9 \
    --image-project=rocky-linux-cloud \
    --boot-disk-size=100GB \
    --boot-disk-type=pd-balanced \
    --tags=splunk-core \
    --shielded-secure-boot \
    --shielded-vtpm \
    --shielded-integrity-monitoring \
    --metadata=enable-oslogin=TRUE \
    --scopes=https://www.googleapis.com/auth/logging.write,https://www.googleapis.com/auth/monitoring.write \
    --project="$GCP_PROJECT_ID"
fi

if gcloud compute instances describe misp-core --zone="$GCP_ZONE" --project="$GCP_PROJECT_ID" >/dev/null 2>&1; then
  echo "  -> VM 'misp-core' already exists; skipping."
else
  gcloud compute instances create misp-core \
    --zone="$GCP_ZONE" \
    --machine-type=e2-standard-2 \
    --network="$GCP_VPC_NAME" \
    --no-address \
    --image-family=rocky-linux-9 \
    --image-project=rocky-linux-cloud \
    --boot-disk-size=100GB \
    --boot-disk-type=pd-balanced \
    --tags=misp-core \
    --resource-policies=misp-study-schedule \
    --shielded-secure-boot \
    --shielded-vtpm \
    --shielded-integrity-monitoring \
    --metadata=enable-oslogin=TRUE \
    --scopes=https://www.googleapis.com/auth/logging.write,https://www.googleapis.com/auth/monitoring.write \
    --project="$GCP_PROJECT_ID"
fi

log "Provisioning complete. Lab inventory (confirm EXTERNAL_IP is empty for lab VMs):"
gcloud compute instances list \
  --filter="name:(splunk-core OR misp-core OR ${WEB_VM_NAME})" \
  --format="table(name,zone,status,networkInterfaces[0].networkIP:label=INTERNAL_IP,networkInterfaces[0].accessConfigs[0].natIP:label=EXTERNAL_IP,tags.items)" \
  --project="$GCP_PROJECT_ID"

cat << NEXT_STEPS

Next verification commands:
  1. Test IAP SSH & Cloud NAT egress on splunk-core:
     gcloud compute ssh splunk-core --zone="${GCP_ZONE}" --project="${GCP_PROJECT_ID}" --tunnel-through-iap \\
       --command="hostnamectl --static && ip -4 -br addr && curl -sI https://dl.rockylinux.org | head -n 1"

  2. Test IAP SSH & Cloud NAT egress on misp-core, then stop it until Phase 3:
     gcloud compute ssh misp-core --zone="${GCP_ZONE}" --project="${GCP_PROJECT_ID}" --tunnel-through-iap \\
       --command="hostnamectl --static && ip -4 -br addr && curl -sI https://dl.rockylinux.org | head -n 1"
     gcloud compute instances stop misp-core --zone="${GCP_ZONE}" --project="${GCP_PROJECT_ID}" --quiet
NEXT_STEPS
EOF

chmod +x gcp/provision-lab.sh