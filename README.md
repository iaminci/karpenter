# Karpenter Installation Guide for AWS EKS

 Set Environment Variables
```
export CLUSTER_NAME="your-cluster-name"
export AWS_PARTITION="aws"
export AWS_REGION="your-region"
export AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export KARPENTER_VERSION=1.8.2  ## Use latest stable version
```
## Delete the old role if it exists
```
aws iam delete-role-policy --role-name KarpenterControllerRole-${CLUSTER_NAME} \
    --policy-name KarpenterControllerPolicy-${CLUSTER_NAME} 2>/dev/null || true
aws iam delete-role --role-name KarpenterControllerRole-${CLUSTER_NAME} 2>/dev/null || true
```

## Get the OIDC issuer URL
```
aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.identity.oidc.issuer" --output text
```

## Create the OIDC Provider Using eksctl
```
eksctl utils associate-iam-oidc-provider \
    --cluster ${CLUSTER_NAME} \
    --region ${AWS_REGION} \
    --approve
```

## Verify OIDC Provider Creation
```
export OIDC_PROVIDER=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.identity.oidc.issuer" --output text | sed -e "s/^https:\/\///")

aws iam list-open-id-connect-providers | grep ${OIDC_PROVIDER}

## You should see output like:
"Arn": "arn:aws:iam::123456789012:oidc-provider/oidc.eks.ap-south-1.amazonaws.com/id/C7E570DBD16C320ED546DA2F8197C63E"
```

## Export OIDC ID
```
export OIDC_ID=$(aws eks describe-cluster --name ${CLUSTER_NAME} --region ${AWS_REGION} \
    --query "cluster.identity.oidc.issuer" --output text | cut -d '/' -f 5)
```

## Create the Karpenter Controller IAM Role:
```
cat << EOF > controller-trust-policy.json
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
          "oidc.eks.${AWS_REGION}.amazonaws.com/id/${OIDC_ID}:sub": "system:serviceaccount:karpenter:karpenter",
          "oidc.eks.${AWS_REGION}.amazonaws.com/id/${OIDC_ID}:aud": "sts.amazonaws.com"
        }
      }
    }
  ]
}
EOF

aws iam create-role --role-name KarpenterControllerRole-${CLUSTER_NAME} \
    --assume-role-policy-document file://controller-trust-policy.json
```

## Attach the IAM Policy:
```
cat << EOF > controller-policy.json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Karpenter",
      "Effect": "Allow",
      "Action": [
        "ec2:CreateFleet",
        "ec2:CreateLaunchTemplate",
        "ec2:CreateTags",
        "ec2:DescribeAvailabilityZones",
        "ec2:DescribeImages",
        "ec2:DescribeInstances",
        "ec2:DescribeInstanceTypeOfferings",
        "ec2:DescribeInstanceTypes",
        "ec2:DescribeLaunchTemplates",
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeSpotPriceHistory",
        "ec2:DescribeSubnets",
        "ec2:RunInstances",
        "ec2:TerminateInstances",
        "ec2:DeleteLaunchTemplate",
        "pricing:GetProducts",
        "ssm:GetParameter"
      ],
      "Resource": "*"
    },
    {
      "Sid": "PassNodeIAMRole",
      "Effect": "Allow",
      "Action": "iam:PassRole",
      "Resource": "arn:aws:iam::590183817564:role/KarpenterNodeRole-${CLUSTER_NAME}"
    },
    {
      "Sid": "EKSClusterEndpointLookup",
      "Effect": "Allow",
      "Action": "eks:DescribeCluster",
      "Resource": "arn:aws:eks:ap-south-1:590183817564:cluster/*"
    },
    {
      "Sid": "AllowInstanceProfileManagement",
      "Effect": "Allow",
      "Action": [
        "iam:CreateInstanceProfile",
        "iam:DeleteInstanceProfile",
        "iam:GetInstanceProfile",
        "iam:ListInstanceProfiles",
        "iam:TagInstanceProfile",
        "iam:AddRoleToInstanceProfile",
        "iam:RemoveRoleFromInstanceProfile"
      ],
      "Resource": "*"
    },
    {
      "Sid": "AllowScopedInstanceProfileCreationActions",
      "Effect": "Allow",
      "Action": [
        "iam:CreateInstanceProfile"
      ],
      "Resource": "*"
    },
    {
      "Sid": "AllowScopedInstanceProfileTagActions",
      "Effect": "Allow",
      "Action": [
        "iam:TagInstanceProfile"
      ],
      "Resource": "*"
    },
    {
      "Sid": "AllowScopedInstanceProfileActions",
      "Effect": "Allow",
      "Action": [
        "iam:AddRoleToInstanceProfile",
        "iam:RemoveRoleFromInstanceProfile",
        "iam:DeleteInstanceProfile"
      ],
      "Resource": "*"
    },
    {
      "Sid": "AllowInstanceProfileReadActions",
      "Effect": "Allow",
      "Action": "iam:GetInstanceProfile",
      "Resource": "*"
    }
  ]
}
EOF

aws iam put-role-policy --role-name KarpenterControllerRole-${CLUSTER_NAME} \
    --policy-name KarpenterControllerPolicy-${CLUSTER_NAME} \
    --policy-document file://controller-policy.json
```

## Create Node IAM Role:
```
aws iam create-role --role-name KarpenterNodeRole-${CLUSTER_NAME} \
    --assume-role-policy-document file://<(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "ec2.amazonaws.com"
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF
)

## Attach required policies
aws iam attach-role-policy --role-name KarpenterNodeRole-${CLUSTER_NAME} \
    --policy-arn arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy
aws iam attach-role-policy --role-name KarpenterNodeRole-${CLUSTER_NAME} \
    --policy-arn arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy
aws iam attach-role-policy --role-name KarpenterNodeRole-${CLUSTER_NAME} \
    --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly
aws iam attach-role-policy --role-name KarpenterNodeRole-${CLUSTER_NAME} \
    --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
```

## Tag Subnets and Security Groups (Private)
```
## Get cluster VPC
export CLUSTER_VPC=$(aws eks describe-cluster --name ${CLUSTER_NAME} \
    --query "cluster.resourcesVpcConfig.vpcId" --output text)

## Tag subnets for Karpenter discovery
for SUBNET in $(aws ec2 describe-subnets \
    --filters "Name=vpc-id,Values=${CLUSTER_VPC}" \
              "Name=tag:Subnet,Values=private" \
    --query 'Subnets[*].SubnetId' --output text); do
  echo "Tagging subnet: ${SUBNET}"
  aws ec2 create-tags --resources ${SUBNET} \
      --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}
done

## Tag security groups
export CLUSTER_SG=$(aws eks describe-cluster --name ${CLUSTER_NAME} \
    --query "cluster.resourcesVpcConfig.clusterSecurityGroupId" --output text)
aws ec2 create-tags --resources ${CLUSTER_SG} \
    --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}
```

## Tag Subnets and Security Groups (Both public and Private)
```
## Get cluster VPC
export CLUSTER_VPC=$(aws eks describe-cluster --name ${CLUSTER_NAME} \
    --query "cluster.resourcesVpcConfig.vpcId" --output text)

## Tag subnets for Karpenter discovery
for SUBNET in $(aws ec2 describe-subnets --filters "Name=vpc-id,Values=${CLUSTER_VPC}" \
    --query 'Subnets[*].SubnetId' --output text); do
  aws ec2 create-tags --resources ${SUBNET} \
      --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}
done

## Tag security groups
export CLUSTER_SG=$(aws eks describe-cluster --name ${CLUSTER_NAME} \
    --query "cluster.resourcesVpcConfig.clusterSecurityGroupId" --output text)
aws ec2 create-tags --resources ${CLUSTER_SG} \
    --tags Key=karpenter.sh/discovery,Value=${CLUSTER_NAME}
```

## Create access entry for the Karpenter node role
```
export KARPENTER_NODE_ROLE="KarpenterNodeRole-${CLUSTER_NAME}"

aws eks create-access-entry \
    --cluster-name ${CLUSTER_NAME} \
    --principal-arn arn:aws:iam::${AWS_ACCOUNT_ID}:role/${KARPENTER_NODE_ROLE} \
    --type EC2_LINUX
```

## Install Karpenter with Helm

```
## Add Karpenter Helm repo
helm repo add karpenter https://charts.karpenter.sh
helm repo update
```
## Install Karpenter (HA)
```
helm install karpenter oci://public.ecr.aws/karpenter/karpenter \
  --namespace karpenter --create-namespace \
  --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterControllerRole-${CLUSTER_NAME}" \
  --set settings.clusterName=${CLUSTER_NAME} \
  --set settings.clusterEndpoint="$(aws eks describe-cluster --name ${CLUSTER_NAME} --query "cluster.endpoint" --output text)" \
  --set defaultProvisioner.create=false \
  --version "${KARPENTER_VERSION}" \
  --wait
```

## Install Karpenter (Single Replica)
```
helm install karpenter oci://public.ecr.aws/karpenter/karpenter \
  --namespace karpenter --create-namespace \
  --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"="arn:aws:iam::${AWS_ACCOUNT_ID}:role/KarpenterControllerRole-${CLUSTER_NAME}" \
  --set settings.clusterName=${CLUSTER_NAME} \
  --set settings.clusterEndpoint="$(aws eks describe-cluster --name ${CLUSTER_NAME} --query "cluster.endpoint" --output text)" \
  --set defaultProvisioner.create=false \
  --set replicas=1 \
  --version "${KARPENTER_VERSION}" \
  --wait
```

## Create a NodePool (Provisioner)
```
cat << EOF > nodepool.yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: default
spec:
  template:
    spec:
      requirements:
        - key: kubernetes.io/arch
          operator: In
          values: ["amd64"]
        - key: kubernetes.io/os
          operator: In
          values: ["linux"]
        - key: karpenter.sh/capacity-type
          operator: In
          values: ["on-demand"]
        - key: karpenter.k8s.aws/instance-category
          operator: In
          values: ["c", "m", "r"]
        - key: karpenter.k8s.aws/instance-generation
          operator: Gt
          values: ["2"]
      nodeClassRef:
        group: karpenter.k8s.aws
        kind: EC2NodeClass
        name: default
  limits:
    cpu: 1000
  disruption:
    consolidationPolicy: WhenEmptyOrUnderutilized
    consolidateAfter: 1m
    budgets:
    - nodes: "10%"
---
apiVersion: karpenter.k8s.aws/v1
kind: EC2NodeClass
metadata:
  name: default
spec:
  amiFamily: AL2023
  amiSelectorTerms:
    - alias: al2023@latest
  role: KarpenterNodeRole-production-encatch
  subnetSelectorTerms:
    - tags:
        karpenter.sh/discovery: encatch
  securityGroupSelectorTerms:
    - tags:
        karpenter.sh/discovery: encatch
EOF
```

## Verify Installation
```
## Check Karpenter pods
kubectl get pods -n karpenter

## Check logs
kubectl logs -f -n karpenter -l app.kubernetes.io/name=karpenter

## Test with a sample deployment
kubectl create deployment inflate --image=public.ecr.aws/eks-distro/kubernetes/pause:3.7
kubectl scale deployment inflate --replicas=10
```

