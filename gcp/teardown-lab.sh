#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/.gcp.env"

echo "Deleting lab VMs and boot disks (preserving existing web server)..."
gcloud compute instances delete splunk-core misp-core --zone="$GCP_ZONE" --quiet || true

echo "Removing lab firewall rules, schedule, Cloud NAT, and Router..."
gcloud compute firewall-rules delete \
  allow-iap-soc-admin allow-iap-ssh-edge \
  allow-edge-to-splunk-9997 allow-splunk-to-misp-443 --quiet || true
gcloud compute resource-policies delete misp-study-schedule --region="$GCP_REGION" --quiet || true
gcloud compute routers nats delete soc-lab-nat --router=soc-lab-router --region="$GCP_REGION" --quiet || true
gcloud compute routers delete soc-lab-router --region="$GCP_REGION" --quiet || true

echo "Verify zero orphaned lab disks remain:"
gcloud compute disks list
