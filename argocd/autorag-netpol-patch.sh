#!/usr/bin/env bash
# One-time, per-cluster fix for the AutoRAG results pages.
#
# The dashboard's AutoRAG UI pod (autorag-ui in redhat-ods-applications) is
# selected by the autorag-allow-ports NetworkPolicy. Its egress rules never
# match traffic to the NooBaa S3 endpoint: OVN-Kubernetes excludes the
# service network from `ipBlock: 0.0.0.0/0`, and after service translation
# the real destination is the noobaa-endpoint pod on its backend port (6001),
# not the service VIP on 80. Every rule covers the wrong port.
#
# Symptom: the results page shows "Unable to fetch RAG patterns" and the
# autorag-ui logs fill with `dial tcp 172.30.x.x:80: i/o timeout` / 502s.
#
# This is RHOAI-operator-managed: if the operator ever reconciles the policy
# back to spec, re-run this script.
set -euo pipefail

oc -n redhat-ods-applications patch networkpolicy autorag-allow-ports --type=json -p \
  '[{"op":"add","path":"/spec/egress/-","value":{"to":[{"namespaceSelector":{"matchLabels":{"kubernetes.io/metadata.name":"openshift-storage"}}}]}}]'

echo "autorag-allow-ports patched: egress to openshift-storage allowed on all ports."
