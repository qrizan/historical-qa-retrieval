# Versions of the external manifests and charts installed into the cluster.
# Release files are also pinned by sha256: a moved tag or a replaced release
# asset makes the install fail instead of changing what is applied.

# Gateway API CRDs, standard channel: the version the AWS Load Balancer
# Controller is built for.
GATEWAY_API_VERSION := v1.6.0
GATEWAY_API_SHA256  := a557172e8348f758479e9ee4000bbbb4b4aa48302a6b73461823ea5349bad56d

# AWS Load Balancer Controller: its own gateway CRDs, from the release tag of
# the controller version, and the Helm chart of the same version.
LBC_VERSION       := v3.7.1
LBC_CHART_VERSION := 3.7.1
LBC_CRDS_SHA256   := e94736cb073d04622d91882626babc4c14acec4f114ec3ea22218c92a4b1515b
