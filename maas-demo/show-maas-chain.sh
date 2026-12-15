#!/usr/bin/env bash
# Module 2.5 — walk the MaaS object model for this cluster (narration aid)
set -euo pipefail

echo "1) AITenant (binds the tenant to a gateway):"
oc get aitenants -A --no-headers 2>/dev/null | awk '{printf "     %s/%s\n",$1,$2}'
echo
echo "2) MaaSTenantConfig (tenant-level settings):"
oc get maastenantconfigs -A --no-headers 2>/dev/null | awk '{printf "     %s/%s  %s\n",$1,$2,$3}'
echo
echo "3) MaaSModelRef (model exposed through MaaS):"
oc get maasmodelrefs -A --no-headers 2>/dev/null | awk '{printf "     %s/%s  %s\n",$1,$2,$3}'
echo
echo "4) MaaSAuthPolicy (who may call):"
oc get maasauthpolicies -A --no-headers 2>/dev/null | awk '{printf "     %s/%s  %s\n",$1,$2,$3}'
echo
echo "5) MaaSSubscription (quota + priority tier):"
oc get maassubscriptions -A --no-headers 2>/dev/null | awk '{printf "     %s/%s  %s\n",$1,$2,$3}'
echo
echo "6) HTTPRoute on maas-default-gateway:"
oc -n cpl-coverage get httproute gemma-4-26b-a4b-it-fp8 --no-headers 2>/dev/null \
  | awk '{printf "     %s\n",$1}'
echo
echo "7) Consumer URL (Route → Gateway):"
echo "     https://$(oc get route maas-gateway-route -n openshift-ingress -o jsonpath='{.spec.host}')/v1/chat/completions"
