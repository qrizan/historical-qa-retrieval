#!/usr/bin/env bash
# Verify the publisher signatures of the operator tools that mise.lock pins with
# a checksum only, on linux-x64 and linux-arm64, and check that each signed
# artifact or checksum file matches the checksum in mise.lock.
#
# mise itself verifies cosign, trivy, ruff, uv and tflint when it locks them
# (`mise lock --check` lists their provenance). kind publishes no signatures.
#
# Usage: mise exec -- scripts/verify-tool-signatures.sh
# Needs cosign, curl, gpg, sha256sum and python3 (3.11 or later, for tomllib).
set -euo pipefail

# Pinned signers. Change them only after checking the publisher's documentation.
KUBECTL_IDENTITY=krel-staging@k8s-releng-prod.iam.gserviceaccount.com
KUBECTL_ISSUER=https://accounts.google.com
GITHUB_ACTIONS_ISSUER=https://token.actions.githubusercontent.com
HASHICORP_FPR=C874011F0AB405110D02105534365D9472D7468F
AWS_CLI_FPR=FB5DB77FD5C118B80511ADA8A6310ACC4672475C
# The Helm maintainer who signed the pinned release (listed in the KEYS file of helm/helm).
HELM_FPR=208DD36ED5BB3745A16743A4C7C6FBB5B91C1155

PLATFORMS="linux-x64 linux-arm64"

cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GNUPGHOME="$work/gnupg"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --quiet --import scripts/keys/*.asc

fail() { echo "FAIL $*" >&2; exit 1; }
fetch() { curl -fsSL --retry 3 -o "$2" "$1"; }

# lock <tool> <field> [platform]: a field of the tool's entry in mise.lock
lock() {
  python3 - "$@" <<'EOF'
import sys, tomllib
tool, field = sys.argv[1], sys.argv[2]
with open("mise.lock", "rb") as f:
    entry = tomllib.load(f)["tools"][tool][0]
if len(sys.argv) > 3:
    entry = entry["platforms." + sys.argv[3]]
print(entry[field].removeprefix("sha256:"))
EOF
}

# match <what> <sha256> <tool> <platform>: compare with the checksum in mise.lock
match() {
  [ -n "$2" ] && [ "$2" = "$(lock "$3" checksum "$4")" ] || fail "$1: sha256 '$2' is not the one in mise.lock"
  echo "ok   $1"
}

# gpg_verify <what> <signature> <file> <primary key fingerprint>
gpg_verify() {
  local status
  status=$(gpg --batch --status-fd 1 --verify "$2" "$3" 2> "$work/gpg.err") || { cat "$work/gpg.err" >&2; fail "$1: bad PGP signature"; }
  awk '$2 == "VALIDSIG" {print $NF}' <<< "$status" | grep -qx "$4" || fail "$1: not signed by $4"
}

# cosign_verify <what> <file> <signature> <certificate> <identity> <issuer>
cosign_verify() {
  cosign verify-blob "$2" --signature "$3" --certificate "$4" \
    --certificate-identity "$5" --certificate-oidc-issuer "$6" > /dev/null 2> "$work/cosign.err" \
    || { cat "$work/cosign.err" >&2; fail "$1: bad cosign signature"; }
}

# Terraform: PGP signature over the SHA256SUMS file, named after the key ID.
v=$(lock terraform version)
base=https://releases.hashicorp.com/terraform/$v
fetch "$base/terraform_${v}_SHA256SUMS" "$work/terraform.sums"
fetch "$base/terraform_${v}_SHA256SUMS.${HASHICORP_FPR: -8}.sig" "$work/terraform.sums.sig"
gpg_verify "terraform $v SHA256SUMS" "$work/terraform.sums.sig" "$work/terraform.sums" "$HASHICORP_FPR"
for p in $PLATFORMS; do
  file=$(basename "$(lock terraform url "$p")")
  match "terraform $v $p" "$(awk -v f="$file" '$2 == f {print $1}' "$work/terraform.sums")" terraform "$p"
done

# Helm: PGP signature (on the GitHub release) over each archive's .sha256sum file.
v=$(lock helm version)
for p in $PLATFORMS; do
  url=$(lock helm url "$p"); file=$(basename "$url")
  fetch "$url.sha256sum" "$work/$file.sha256sum"
  fetch "https://github.com/helm/helm/releases/download/v$v/$file.sha256sum.asc" "$work/$file.sha256sum.asc"
  gpg_verify "helm $v $p" "$work/$file.sha256sum.asc" "$work/$file.sha256sum" "$HELM_FPR"
  match "helm $v $p" "$(awk -v f="$file" '$2 == f {print $1}' "$work/$file.sha256sum")" helm "$p"
done

# trufflehog: keyless cosign signature over the checksums file, from the release workflow.
v=$(lock trufflehog version)
base=https://github.com/trufflesecurity/trufflehog/releases/download/v$v
for ext in "" .sig .pem; do fetch "$base/trufflehog_${v}_checksums.txt$ext" "$work/trufflehog.sums$ext"; done
cosign_verify "trufflehog $v checksums" "$work/trufflehog.sums" "$work/trufflehog.sums.sig" "$work/trufflehog.sums.pem" \
  "https://github.com/trufflesecurity/trufflehog/.github/workflows/release.yml@refs/tags/v$v" "$GITHUB_ACTIONS_ISSUER"
for p in $PLATFORMS; do
  file=$(basename "$(lock trufflehog url "$p")")
  match "trufflehog $v $p" "$(awk -v f="$file" '$2 == f {print $1}' "$work/trufflehog.sums")" trufflehog "$p"
done

# kubectl: keyless cosign signature over each binary.
v=$(lock kubectl version)
for p in $PLATFORMS; do
  url=$(lock kubectl url "$p"); bin="$work/kubectl-$p"
  for ext in "" .sig .cert; do fetch "$url$ext" "$bin$ext"; done
  cosign_verify "kubectl $v $p" "$bin" "$bin.sig" "$bin.cert" "$KUBECTL_IDENTITY" "$KUBECTL_ISSUER"
  match "kubectl $v $p" "$(sha256sum "$bin" | cut -d' ' -f1)" kubectl "$p"
  rm -f "$bin"
done

# AWS CLI: PGP signature over each installer zip.
v=$(lock aws-cli version)
for p in $PLATFORMS; do
  url=$(lock aws-cli url "$p"); zip="$work/awscli-$p.zip"
  fetch "$url" "$zip"; fetch "$url.sig" "$zip.sig"
  gpg_verify "aws-cli $v $p" "$zip.sig" "$zip" "$AWS_CLI_FPR"
  match "aws-cli $v $p" "$(sha256sum "$zip" | cut -d' ' -f1)" aws-cli "$p"
  rm -f "$zip"
done

echo "all publisher signatures verified and matching mise.lock"
