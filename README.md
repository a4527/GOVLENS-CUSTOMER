# Customer sandbox Terraform repository starter

Copy these files into a new, customer-owned private repository. They are a non-deploying starter only: the customer must supply the state backend, a globally unique bucket name, reviewer-approved OIDC roles, and a generated `.terraform.lock.hcl` before any workflow is run. A public repository is allowed only for an explicitly approved disposable test with no customer data, credentials, policy material, state file, or production configuration.

This disposable customer sandbox contains the S3 assessment target plus deliberately non-compliant EC2, RDS, and ALB targets. By default only the S3 bucket (5 resources) is created; set `enable_multiresource = true` to also create the EC2/RDS/ALB fixture and its VPC. Those exist to exercise multi-resource policy evaluation, cost money per hour, and get new resource IDs on every apply; they are not a production workload. The repository contains no account IDs, credentials, policy text, state, or customer data.

The multi-resource fixture is plan-first. A Terraform plan may be generated through the `workload-plan` environment, but creating the resources would incur AWS charges and therefore requires a separate protected `workload-apply` approval. Availability Zones are explicit inputs so the restricted plan role does not need account-wide discovery permissions. For the same reason the EC2 image is pinned to a resolved AMI ID in `image.auto.tfvars` (an AWS-owned Amazon Linux 2023 image) rather than discovered at plan time; refresh that value if the Region or baseline changes.

Expected policy violations:

- S3: public access block disabled (all four flags `false`, automatically remediable) and server access logging absent (human review). See the [sandbox teardown and baseline restore runbook](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/RUNBOOK.md#94-sandbox-workload-teardown과-기준선-복원) to reset the demo after verification.
- EC2: public IP requested in a private subnet, unrestricted SSH/HTTP ingress, and unencrypted root EBS.
- RDS: public accessibility, unrestricted MySQL ingress, storage encryption disabled, IAM DB authentication disabled, and log exports disabled.
- ALB: public plaintext HTTP listener and access logging disabled.

`terraform output assessment_resources` returns the resource coordinates (S3 only, or all four with `enable_multiresource`) needed by the platform's protected assessment runtime configuration after an approved apply.

## Install

1. Copy `backend.hcl.example` to the customer-controlled `backend.hcl` and replace every placeholder.
2. Copy `terraform.tfvars.example` to a protected customer variable source or customer-controlled `terraform.tfvars`; choose a globally unique bucket name.
3. In the customer repository, initialize and lock the exact providers:

   ```bash
   terraform init -backend-config=backend.hcl
   terraform providers lock
   ```

   Commit `.terraform.lock.hcl`; do not commit `backend.hcl` or `terraform.tfvars` if they identify the customer.
4. Manually install the platform workflow templates and canonical hash helper described in the platform [RUNBOOK](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/RUNBOOK.md) §6.5. Do not put role, state, or sandbox bucket values in the copied workflows: configure `AWS_REGION`, each role ARN, the shared state bucket/key/lock-table values, and `SANDBOX_BUCKET_NAME` as GitHub Environment variables instead.
5. Submit the first baseline through a normal customer PR. Never run local `terraform apply`; actual apply is through the protected GitHub workflow.

## Workload permissions

`onboarding/workload-policy.yaml` defines this repository's customer-owned Plan (read) and Apply (write) managed policies, limited to the services above, the approved Region, and the one sandbox bucket. The platform's `workload-onboarding` stack attaches them to the Terraform Plan/Apply roles; `scripts/sandbox-bootstrap.sh customer` in the platform repository deploys both.

## State conventions

The backend uses one state key per customer/repository workspace. The concrete key belongs in customer-controlled `backend.hcl`; this template provides no default to prevent accidental state sharing.
