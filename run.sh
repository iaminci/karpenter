#!/bin/bash

export CLUSTER_NAME="production-encatch"  # CHANGE THIS
export AWS_REGION="ap-south-1"
export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export OIDC_ID=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.identity.oidc.issuer" --output text | cut -d '/' -f 5)

echo "=========================================="
echo "ENVIRONMENT VARIABLES"
echo "=========================================="
echo "Cluster Name: ${CLUSTER_NAME}"
echo "Region: ${AWS_REGION}"
echo "Account ID: ${AWS_ACCOUNT_ID}"
echo "OIDC ID: ${OIDC_ID}"
echo ""

echo "=========================================="
echo "OIDC PROVIDER CHECK"
echo "=========================================="
OIDC_ARN=$(aws iam list-open-id-connect-providers --query "OpenIDConnectProviderList[?contains(Arn, '${OIDC_ID}')].Arn" --output text)
if [ -z "$OIDC_ARN" ]; then
    echo "❌ OIDC provider NOT FOUND for ID: ${OIDC_ID}"
else
    echo "✅ OIDC provider exists: ${OIDC_ARN}"
fi
echo ""

echo "=========================================="
echo "IAM ROLE TRUST POLICY"
echo "=========================================="
aws iam get-role --role-name KarpenterControllerRole-${CLUSTER_NAME} \
    --query 'Role.AssumeRolePolicyDocument' 2>/dev/null || echo "❌ Role not found"
echo ""

echo "=========================================="
echo "SERVICE ACCOUNT DETAILS"
echo "=========================================="
SA_ROLE_ARN=$(kubectl get sa karpenter -n karpenter -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}' 2>/dev/null)
echo "Service Account Role ARN: ${SA_ROLE_ARN}"
echo "Expected Role ARN: arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterControllerRole-${CLUSTER_NAME}"
if [ "${SA_ROLE_ARN}" == "arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterControllerRole-${CLUSTER_NAME}" ]; then
    echo "✅ Role ARN matches"
else
    echo "❌ Role ARN MISMATCH"
fi
echo ""

echo "=========================================="
echo "EXPECTED TRUST POLICY"
echo "=========================================="
cat << EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::${AWS_ACCOUNT_ID}:oidc-provider/oidc.eks.${AWS_REGION}.amazonaws.com/id/${OIDC_ID}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "oidc.eks.${AWS_REGION}.amazonaws.com/id/${OIDC_ID}:aud": "sts.amazonaws.com",
          "oidc.eks.${AWS_REGION}.amazonaws.com/id/${OIDC_ID}:sub": "system:serviceaccount:karpenter:karpenter"
        }
      }
    }
  ]
}
EOF
echo ""

echo "=========================================="
echo "KARPENTER POD DETAILS"
echo "=========================================="
kubectl get pods -n karpenter
echo ""
kubectl get pods -n karpenter -o jsonpath='{.items[0].spec.serviceAccountName}'
echo " <- Service Account Name"
echo ""

echo "=========================================="
echo "POD ENVIRONMENT VARIABLES"
echo "=========================================="
kubectl get pods -n karpenter -o jsonpath='{.items[0].spec.containers[0].env[?(@.name=="AWS_ROLE_ARN")].value}' 2>/dev/null
echo " <- AWS_ROLE_ARN in pod (if set)"
echo ""