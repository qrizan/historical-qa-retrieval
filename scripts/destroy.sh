#!/usr/bin/env bash
# Destroys the platform layer in a fixed order, so that no load balancer is left
# behind: a leftover ALB keeps billing and blocks deleting the VPC.
#   1. Uninstall the app release; its Gateway owns the ALB.
#   2. Wait until the Load Balancer Controller has deleted every AWS resource it created.
#   3. Uninstall the controller.
#   4. terraform destroy, which shows the plan and asks for "yes".
#   5. Check that nothing tagged as part of the platform layer is left.
# Steps 1-3 are skipped when the cluster does not exist.
#
# Run it with `make destroy`: it sets the variables below and runs this script
# under `mise exec`, so the pinned terraform, kubectl, helm and aws are on PATH
# (kubectl also runs aws to get its token).
set -euo pipefail

: "${PLATFORM_DIR:?}" "${EKS_CONTEXT:?}" "${LBC_RELEASE:?}" "${APP_NAME:?}" "${APP_NAMESPACE:?}"

# The controller tags what it creates with this key: its IAM policy only allows
# creating load balancers, target groups and security groups that carry it.
# Key only, any value: only this project's cluster runs the controller here.
LBC_TAG_FILTER='[{"Key":"elbv2.k8s.aws/cluster"}]'

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
mask() { sed -E 's/\b[0-9]{12}\b/XXXXXXXXXXXX/g'; } # hide the account ID in ARNs
tf() { terraform -chdir="$PLATFORM_DIR" "$@"; }
# Evaluates one root-module expression such as var.region; works with an empty state.
tf_eval() { echo "$1" | tf console | tr -d '"'; }

# ARNs of resources in the region that match the tag filters, except KMS keys:
# a deleted cluster's key waits in "pending deletion", which is not billed.
tagged() {
  aws resourcegroupstaggingapi get-resources --region "$region" --tag-filters "$@" \
    --query "ResourceTagMappingList[?!contains(ResourceARN, ':kms:')].ResourceARN" \
    --output text | tr '\t' '\n' | sed '/^$/d'
}

# Polls until no resource matches the tag filters, because AWS deletes some
# resources asynchronously; fails with the remaining ARNs after the timeout.
wait_gone() {
  local what=$1 timeout=$2
  shift 2
  local deadline=$((SECONDS + timeout)) left
  while true; do
    left=$(tagged "$@")
    if [[ -z $left ]]; then
      echo "none left: $what"
      return
    fi
    if ((SECONDS >= deadline)); then
      printf '%s\n' "$left" | mask >&2
      die "still present after ${timeout}s: $what"
    fi
    echo "waiting for $(wc -l <<<"$left") resource(s): $what"
    sleep 15
  done
}

step "AWS identity"
aws sts get-caller-identity --query Arn --output text | mask

step "Terraform init"
tf init -backend-config=backend.hcl

region=$(tf_eval var.region)
project=$(tf_eval local.project)
[[ -n $region && -n $project ]] || die "could not read var.region or local.project"

# No output before the first successful apply; after a failed destroy the output
# can outlive the cluster, so AWS has the final word.
cluster=$(tf output -raw cluster_name 2>/dev/null || true)
cluster_exists=false
if [[ -n $cluster ]]; then
  cluster_exists=$(aws eks list-clusters --region "$region" \
    --query "contains(clusters, '$cluster')" --output json)
fi
echo "region=$region project=$project cluster=${cluster:-none} exists=$cluster_exists"

if [[ $cluster_exists == true ]]; then
  step "Check kubectl access to $cluster"
  if ! kubectl --context "$EKS_CONTEXT" --request-timeout=20s get namespace kube-system -o name >/dev/null; then
    die "cluster $cluster exists but kubectl context $EKS_CONTEXT cannot reach it.
Refresh the kubeconfig:
  aws eks update-kubeconfig --name $cluster --region $region --alias $EKS_CONTEXT --user-alias $EKS_CONTEXT
or, if your public IP changed, update cluster_endpoint_allowed_cidrs and run make platform.
Then run make destroy again."
  fi

  step "Uninstall $APP_NAME (its Gateway owns the load balancer)"
  helm --kube-context "$EKS_CONTEXT" uninstall "$APP_NAME" --namespace "$APP_NAMESPACE" \
    --ignore-not-found --wait --cascade foreground --timeout 10m

  step "Wait until the controller has deleted its AWS resources"
  wait_gone "Load Balancer Controller resources" 600 "$LBC_TAG_FILTER"

  step "Uninstall $LBC_RELEASE"
  lbc_namespace=$(tf output -raw lbc_namespace)
  helm --kube-context "$EKS_CONTEXT" uninstall "$LBC_RELEASE" --namespace "$lbc_namespace" \
    --ignore-not-found --wait --timeout 5m
else
  step "No cluster: skipping the Kubernetes steps"
fi

step "terraform destroy"
tf destroy
# The exit code after answering anything but "yes" is not documented, so ask
# Terraform whether anything is left: 0 = nothing to destroy, 2 = resources left.
# state list is not used: it fails when no state file exists yet.
rc=0
tf plan -destroy -detailed-exitcode -input=false >/dev/null || rc=$?
case $rc in
  0) echo "nothing left in the state" ;;
  2) die "resources are still in the state; destroy was cancelled or failed" ;;
  *) die "terraform plan -destroy failed" ;;
esac

step "Leftover check"
wait_gone "platform layer resources" 300 "Key=Project,Values=$project" "Key=Layer,Values=platform"
wait_gone "Load Balancer Controller resources" 300 "$LBC_TAG_FILTER"

step "Platform layer destroyed. Check Cost Explorer in 1-2 days."
