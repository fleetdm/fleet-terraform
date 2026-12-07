#!/bin/bash
# Deletes the maintenance page rule migrate.sh adds to a listener.  The module runs it after every
# migration, and it can be run by hand.  Deletes only the rule at the given priority, and only if
# it is tagged as belonging to the given ECS cluster and service.  Exits 0 when that rule is
# already gone; fails only when it still exists and could not be removed.
#
# Usage: bash remove-maintenance-page.sh <listener-arn> <ecs-cluster> <ecs-service> [priority, default 50]
# Uses the AWS CLI credentials in the environment.  Set ASSUME_ROLE_ARN (and optionally
# ASSUME_ROLE_SESSION_NAME) to assume a role first, as the module does with assume_role_arn.
set -euo pipefail
export AWS_PAGER=""

USAGE="Usage: bash remove-maintenance-page.sh <listener-arn> <ecs-cluster> <ecs-service> [priority, default 50]"
LISTENER_ARN="${1:?${USAGE}}"
ECS_CLUSTER="${2:?${USAGE}}"
ECS_SERVICE="${3:?${USAGE}}"
PRIORITY="${4:-50}"
REGION="$(printf '%s' "${LISTENER_ARN}" | cut -d: -f4)"

# Must match migrate.sh.
MAINTENANCE_TAG_KEY="fleet-terraform:managed-by"
OWNER="${ECS_CLUSTER##*/}/${ECS_SERVICE##*/}"

if [ -n "${ASSUME_ROLE_ARN:-}" ]; then
	# Same default as migrate.sh, for role trust policies that restrict the session name.
	SESSION_NAME="${ASSUME_ROLE_SESSION_NAME:-migrate-$(date +%s)}"
	echo "Assuming role ${ASSUME_ROLE_ARN} with session name ${SESSION_NAME}" >&2
	CREDENTIALS="$(aws sts assume-role --role-arn "${ASSUME_ROLE_ARN}" --role-session-name "${SESSION_NAME}" --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text)"
	read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN <<< "${CREDENTIALS}"
	export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
fi

# Runs an elbv2 call, treating the given "not found" error as success: the rule is already gone.
# Any other failure, such as AccessDenied, does not prove that, so it still fails.
function elbv2_unless(){
	local NOT_FOUND="${1:?}" ERR
	shift
	ERR="$(aws elbv2 "$@" 2>&1 >&3)" && return 0
	case "${ERR}" in *"(${NOT_FOUND})"*) return 0 ;; esac
	printf '%s\n' "${ERR}" >&2
	return 1
} 3>&1

RULE_ARN="$(elbv2_unless ListenerNotFound describe-rules --region "${REGION}" --listener-arn "${LISTENER_ARN}" --query "Rules[?Priority=='${PRIORITY}'].RuleArn" --output text)"
if [ -z "${RULE_ARN}" ] || [ "${RULE_ARN}" = "None" ]; then
	echo "No maintenance page rule for ${OWNER} at priority ${PRIORITY}; nothing to remove."
	exit 0
fi

TAG="$(elbv2_unless RuleNotFound describe-tags --region "${REGION}" --resource-arns "${RULE_ARN}" --query "TagDescriptions[0].Tags[?Key=='${MAINTENANCE_TAG_KEY}'].Value | [0]" --output text)"
if [ -z "${TAG}" ]; then
	echo "No maintenance page rule for ${OWNER} at priority ${PRIORITY}; nothing to remove."
	exit 0
fi
if [ "${TAG}" != "${OWNER}" ]; then
	echo "No maintenance page rule for ${OWNER} at priority ${PRIORITY}; leaving the rule there, which is not tagged for it: ${RULE_ARN}"
	exit 0
fi

if ! elbv2_unless RuleNotFound delete-rule --region "${REGION}" --rule-arn "${RULE_ARN}"; then
	echo "ERROR: could not remove the maintenance page rule; Fleet stays behind it until it is removed: ${RULE_ARN}" >&2
	exit 1
fi
echo "Deleted maintenance page rule: ${RULE_ARN}"
