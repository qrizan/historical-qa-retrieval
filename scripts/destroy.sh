#!/usr/bin/env bash
# Destroys the platform layer in a fixed order, so that no load balancer is left
# behind: a leftover ALB keeps billing and blocks deleting the VPC.
#   1. Uninstall the app release; its Gateway owns the ALB.
#   2. Wait until the Load Balancer Controller has deleted every AWS resource it created.
#   3. Uninstall the controller.
#   4. terraform destroy, which shows the plan and asks for "yes".
#   5. Check that the cluster, the VPC and the Elastic IPs are gone.
# Steps 1-3 are skipped when the cluster does not exist.
#
# Whether a resource still exists is always asked of the service that owns it
# (EKS, ELB, EC2). The tagging API is only printed as a report: it keeps
# listing deleted resources for a while after they are gone.
#
# Run it with `make destroy`: it sets the variables below and runs this script
# under `mise exec`, so the pinned terraform, kubectl, helm and aws are on PATH
# (kubectl also runs aws to get its token).
set -euo pipefail
# Also stop when a command inside $(...) fails.
shopt -s inherit_errexit

: "${PLATFORM_DIR:?}" "${EKS_CONTEXT:?}" "${LBC_RELEASE:?}" "${APP_NAME:?}" "${APP_NAMESPACE:?}"

# The controller tags what it creates with this key: its IAM policy only allows
# creating load balancers, target groups and security groups that carry it.
# Key only, any value: only this project's cluster runs the controller here.
LBC_TAG_KEY=elbv2.k8s.aws/cluster

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
mask() { sed -E 's/\b[0-9]{12}\b/XXXXXXXXXXXX/g'; } # hide the account ID in ARNs
tf() { terraform -chdir="$PLATFORM_DIR" "$@"; }
# Evaluates one root-module expression such as var.region; works with an empty state.
tf_eval() { echo "$1" | tf console | tr -d '"'; }

# Uninstalls a Helm release only if it exists: with --ignore-not-found, helm
# prints "uninstalled" even for a release that was never installed.
helm_uninstall() {
  local release=$1 namespace=$2 found
  shift 2
  # Helm 4 lists releases in every status (deployed, failed, pending...) by default.
  found=$(helm --kube-context "$EKS_CONTEXT" list --namespace "$namespace" --short --filter "^${release}\$")
  if [[ -z $found ]]; then
    echo "release \"$release\" not installed"
    return
  fi
  helm --kube-context "$EKS_CONTEXT" uninstall "$release" --namespace "$namespace" "$@"
}

# Load balancers, target groups and controller security groups still in the VPC.
lbc_resources() {
  aws elbv2 describe-load-balancers --region "$region" \
    --query "LoadBalancers[?VpcId=='$vpc_id'].LoadBalancerArn" --output text
  aws elbv2 describe-target-groups --region "$region" \
    --query "TargetGroups[?VpcId=='$vpc_id'].TargetGroupArn" --output text
  aws ec2 describe-security-groups --region "$region" \
    --filters "Name=vpc-id,Values=$vpc_id" "Name=tag-key,Values=$LBC_TAG_KEY" \
    --query 'SecurityGroups[].GroupId' --output text
}

# The cluster (named after the project, see cluster.tf), the VPC and the Elastic
# IPs of this layer that still exist. AWS only deletes a VPC once its instances,
# load balancers, NAT gateway, endpoints, subnets and security groups are gone,
# so a missing VPC proves they are gone too. Elastic IPs live outside the VPC.
platform_leftovers() {
  local tags=("Name=tag:Project,Values=$project" "Name=tag:Layer,Values=platform")
  aws eks list-clusters --region "$region" --query "clusters[?@=='$project']" --output text
  aws ec2 describe-vpcs --region "$region" --filters "${tags[@]}" --query 'Vpcs[].VpcId' --output text
  aws ec2 describe-addresses --region "$region" --filters "${tags[@]}" \
    --query 'Addresses[].AllocationId' --output text
}

# Report only: ARNs the tagging API still lists for the given tag filters,
# except KMS keys (a deleted cluster's key waits in "pending deletion", which is not billed).
tagged() {
  aws resourcegroupstaggingapi get-resources --region "$region" --tag-filters "$@" \
    --query "ResourceTagMappingList[?!contains(ResourceARN, ':kms:')].ResourceARN" --output text
}

# One resource per line, without blank lines.
lines() { tr '\t' '\n' | sed '/^$/d'; }

# Runs a check function until it prints nothing; fails with its output after
# the timeout (seconds).
wait_until_empty() {
  local what=$1 timeout=$2 check=$3
  local deadline=$((SECONDS + timeout)) left
  while true; do
    left=$("$check" | lines)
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
  vpc_id=$(tf output -raw vpc_id)

  step "Uninstall $APP_NAME (its Gateway owns the load balancer)"
  helm_uninstall "$APP_NAME" "$APP_NAMESPACE" --wait --cascade foreground --timeout 10m

  step "Wait until the controller has deleted its AWS resources in $vpc_id"
  wait_until_empty "load balancers, target groups and controller security groups" 600 lbc_resources

  step "Uninstall $LBC_RELEASE"
  lbc_namespace=$(tf output -raw lbc_namespace)
  helm_uninstall "$LBC_RELEASE" "$lbc_namespace" --wait --timeout 5m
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

step "Tagging API report (can still list resources deleted minutes ago)"
listed=$({
  tagged "Key=Project,Values=$project" "Key=Layer,Values=platform"
  tagged "[{\"Key\":\"$LBC_TAG_KEY\"}]"
} | lines | sort -u)
printf '%s\n' "${listed:-none}" | mask

step "Leftover check: EKS cluster, VPC and Elastic IPs"
left=$(platform_leftovers | lines)
if [[ -n $left ]]; then
  printf '%s\n' "$left" >&2
  die "still present (see above)"
fi
echo "none left"

step "Platform layer destroyed. Check Cost Explorer in 1-2 days."
