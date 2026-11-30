# Customer workload onboarding runbook

This runbook is the request package for a customer's first protected sandbox deployment. It starts before a Terraform workload or AWS workload resource exists and ends when the platform operator has every reference it needs to evaluate and remediate that workload. The platform repository never stores the customer's account ID, role ARNs, state bucket name, GitHub token, External ID, Terraform variables, policy originals, or Terraform state.

The customer creates a separate, customer-owned Terraform repository. Do not run the template in this repository, and do not use a production account for the first exercise. A real customer repository must be private. A public repository is permitted only for an explicitly approved disposable test, with no customer identifiers, credentials, policy material, state file, or production configuration.

## 0. Setup order and who does what

Govlens is installed in the customer's own AWS account (PRD "Customer-Deployed"); it is not a service run from another company's account. "Platform operator" below is the team that installs and runs that Govlens platform, and "customer" is the team that owns a Terraform workload; both usually belong to the same organization. The platform and a workload may share one AWS account or use separate accounts; this runbook works for both and notes where they differ. No extra AWS or GitHub account is created for Govlens.

The [deployment path diagram](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/design/architecture/C4-DEPLOYMENT.md) numbers the setup in four steps. Steps 1 and 2 are the platform operator's; this runbook covers steps 3 and 4 and the handover between them.

| Step | Owner | What it creates | Credential used |
| --- | --- | --- | --- |
| 1 bootstrap | Platform operator | Platform deploy roles, Lambda code bucket | Operator's local AWS credentials |
| 2 foundation | Platform operator | The platform runtime, including the Worker role the customer trusts | GitHub OIDC → platform deploy role |
| 3 onboarding | **Customer** (External ID from the platform operator) | Terraform state backend, Plan/Apply roles, read role | Customer administrator's local AWS credentials |
| 4 workload | **Customer** (Terraform) | The customer's actual resources | GitHub OIDC → Apply role, after platform and Environment approval |

Onboarding (step 3) is the preparation that lets the customer's Terraform run and lets the platform read its result. It is not the workload itself: after step 3 the customer account has no workload resource yet.

## 1. Customer decisions and evidence request

The customer administrator supplies the following through the approved customer channel or protected GitHub Environment, never a repository issue, PR body, or chat transcript.

| Item | Customer action | Acceptance condition |
| --- | --- | --- |
| Sandbox boundary | Select an AWS sandbox account and an owner | It is separate from production and approved for creating the workload's test resources. |
| Terraform repository | Create an empty private IaC repository and name its default branch | The customer owns administration and branch protection. A public repository is a test-only exception under the boundary above. |
| Reviewers | Nominate Terraform and security reviewers | Apply requires at least one reviewer who is not the workflow initiator. |
| Region | Select the approved sandbox Region | It matches the platform's approved model profile; currently `us-east-1`. |
| Workload permissions | Write the managed policies the Plan and Apply roles need | Plan is read-only (`Describe*`/`Get*`/`List*`); Apply covers only the services the workload manages. No `AdministratorAccess` or wildcard write. |
| State backend, OIDC roles, read role | Deploy the onboarding stack (section 3) | Bucket is versioned, encrypted, TLS-only, and bucket-owner-enforced; each role trust is limited to the exact repository OIDC subject and Environment. |
| GitHub Environments | Create `workload-plan` and `workload-apply` (section 4) | Both require reviewers and allow only the default branch; both hold the same state backend variables. |
| Platform connection | Install the platform GitHub App on this repository only (section 4.3) | Permissions as listed in section 4.3; never `workflows: write`. |

The customer owns workload-specific IAM permissions. A generic template cannot know which AWS services their Terraform will manage, so it must not grant `AdministratorAccess` or wildcard write access merely to make a first run easier.

## 2. Credentials and how they are passed

No long-lived AWS access key is stored in GitHub. Every GitHub Actions job exchanges a short-lived GitHub OIDC token for temporary role credentials. Identifying values (account ID, ARNs, bucket and table names) live only in GitHub Environment variables and in the platform operator's protected Secrets, never in the repository.

| Credential | Held by | Lifetime | Used for | How it is passed |
| --- | --- | --- | --- | --- |
| Customer administrator AWS credentials | Administrator's workstation | Long-lived | Deploying the onboarding stacks (section 3) only | Never leaves the workstation; not given to the platform or GitHub. |
| Customer administrator GitHub login (`gh`) | Administrator's workstation | Long-lived | Reading the OIDC subject, creating Environments and variables | Never stored in the repository. |
| GitHub OIDC token | Issued by GitHub per job | Minutes | Proving "this repository, this Environment" to AWS STS | `aud` must be `sts.amazonaws.com`; `sub` must equal `<subject prefix>:environment:<Environment>` in the role trust. |
| Plan / Apply role credentials | The running job | 1 hour (STS) | `terraform plan` (read + state lock) / approved `terraform apply` | Obtained by `configure-aws-credentials` from the role ARN in the Environment variable. |
| External ID | Platform account Secrets Manager (created by the platform operator, one per workload repository) | Until rotated | Required by the read role trust; proves the caller is the platform Worker for this workload | The platform operator gives the value to the customer administrator through the protected channel; the onboarding stack takes it as the NoEcho `ReadRoleExternalId` parameter. Never copied into a repository, PR, ticket, or chat. |
| GitHub App credential (`app_id`, `installation_id`, `private_key`) | Platform account Secrets Manager | Until the key is rotated | The Worker mints a 1-hour installation token from it whenever it needs one, narrowed to this repository and one use (section 4.3) | Stored once as JSON by the platform operator; the platform reads it by Secret ARN. No token has to be renewed by hand. A PAT is not supported. |
| Platform Worker role credentials | Platform Lambda | 1 hour (STS) | `AssumeRole` into the customer read role with the External ID | Granted only for the exact read role ARNs the operator configures. |

### GitHub OIDC subject

A role trust must match the `sub` that GitHub actually issues. A repository with immutable OIDC subjects issues `repo:<owner>@<owner-id>/<repository>@<repository-id>:environment:<Environment>`; the name-based `repo:<owner>/<repository>` prefix then fails every `AssumeRoleWithWebIdentity` with `Not authorized`. Read the prefix instead of building it:

```bash
gh api repos/<owner>/<repository>/actions/oidc/customization/sub --jq .sub_claim_prefix
```

If `use_default` is `false` (a custom claim template), stop: the onboarding trust supports only the default subject.

## 3. AWS onboarding (step 3)

Run these with the customer administrator's credentials in the customer sandbox account. Confirm the account first (`aws sts get-caller-identity`).

### 3.1 Inputs

| Input | Source | Example |
| --- | --- | --- |
| `ProjectName`, `PlatformEnvironment` | Platform operator | `govlens`, `sandbox` — resources are named `<project>-<environment>-*` |
| `PlatformWorkerRoleArn` | Platform operator (foundation output) | `arn:aws:iam::<platform account>:role/<project>-<environment>-workflow-runtime` |
| `GitHubOidcProviderArn` | Customer account (section 3.2) | `arn:aws:iam::<account>:oidc-provider/token.actions.githubusercontent.com` |
| `WorkloadRepositorySubjectPrefix` | `gh api` (section 2) | `repo:<owner>@<id>/<repository>@<id>` |
| `ReadRoleExternalId` | Platform operator (External ID Secret value, protected channel) | 48 random letters and digits |
| `PlanEnvironment`, `ApplyEnvironment` | Default | `workload-plan`, `workload-apply` |
| Workload policy ARNs | Section 3.3 output | Plan: read policy; Apply: read + write policies |
| Sandbox bucket name | Customer | Globally unique and opaque; no customer names, policy text, or production identifiers |
| Owner tag | Customer | Value of the common `Owner` tag |

### 3.2 GitHub OIDC provider

The account needs one IAM OIDC provider for GitHub. Reuse it if it exists; create it only if it does not:

```bash
aws iam list-open-id-connect-providers
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com
```

If another project's IaC manages an existing provider, keep that ownership in mind: destroying that project would remove the provider this onboarding depends on.

### 3.3 Workload permission stack

Deploy the customer-owned Plan/Apply policies. [`customer-demo/onboarding/workload-policy.yaml`](../onboarding/workload-policy.yaml) is the reference for the demo workload; a real customer writes its own for the services it manages.

```bash
aws cloudformation deploy --stack-name <project>-<environment>-workload-policy \
  --template-file onboarding/workload-policy.yaml --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides ProjectName=<project> PlatformEnvironment=<environment> \
    SandboxBucketName=<sandbox bucket> ApprovedRegion=us-east-1 \
  --tags Owner=<owner> Project=<project> Layer=workload-onboarding
```

Outputs: `PlanPolicyArn`, `ApplyPolicyArn`.

### 3.4 Onboarding stack

[`workload-onboarding.yaml`](https://github.com/a4527/GOVLENS-SERVICE/blob/main/infrastructure/cloudformation/workload-onboarding.yaml) creates the state backend, the Plan and Apply OIDC roles, and the read role. The read role trust uses the External ID the platform generated; the stack does not create a Secret of its own.

```bash
aws cloudformation deploy --stack-name <project>-<environment>-workload-onboarding \
  --template-file infrastructure/cloudformation/workload-onboarding.yaml \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides ProjectName=<project> PlatformEnvironment=<environment> \
    GitHubOidcProviderArn=<provider ARN> \
    WorkloadRepositorySubjectPrefix=<subject prefix> \
    PlatformWorkerRoleArn=<Worker role ARN> \
    ReadRoleExternalId=<External ID from the platform operator> \
    PlanWorkloadPolicyArns=<PlanPolicyArn> \
    ApplyWorkloadPolicyArns=<PlanPolicyArn>,<ApplyPolicyArn> \
  --tags Owner=<owner> Project=<project> Layer=workload-onboarding
```

Review the change set before executing it (`--no-execute-changeset`, then `aws cloudformation describe-change-set`). Expected: six new resources — state bucket and its policy, lock table, Plan role, Apply role, read role — and `WorkloadRepositorySubjectPrefix` equal to the `gh api` value.

| Output | Used as |
| --- | --- |
| `TerraformStateBucketName` | `TF_STATE_BUCKET` |
| `TerraformLockTableName` | `TF_LOCK_TABLE` |
| `TerraformPlanRoleArn` | `TF_PLAN_ROLE_ARN` |
| `TerraformApplyRoleArn` | `TF_APPLY_ROLE_ARN` |
| `CustomerReadRoleArn` | Handover (section 5.2) |

Check the read role after deployment: its trust allows only `PlatformWorkerRoleArn` with the `sts:ExternalId` condition, and its permissions are read-only with no wildcard action.

### 3.5 Platform sandbox shortcut

In the platform's single-account sandbox, [`scripts/sandbox-bootstrap.sh`](https://github.com/a4527/GOVLENS-SERVICE/blob/main/scripts/sandbox-bootstrap.sh) `customer` runs sections 2 (subject lookup), 3.3, and 3.4 in order, previews each change set, and skips stacks that have not changed. Because platform and workload share the account, it also plays the platform operator's part: it creates the External ID Secret `<project>-<environment>/external-id/<repository>` once (reusing it on later runs) and passes its value to the stack.

| Environment variable | Meaning |
| --- | --- |
| `EXPECTED_AWS_ACCOUNT_ID` | The script stops if the current credentials belong to another account |
| `OWNER_TAG` | Common `Owner` tag |
| `WORKLOAD_REPOSITORY` | `<owner>/<repository>` of the customer Terraform repository |
| `SANDBOX_BUCKET_NAME` | Sandbox bucket name for the workload policy |
| `CUSTOMER_DEMO_DIR` | Optional; path to the customer-demo checkout (default `../customer-demo`) |

The foundation must already exist: the script refuses to run without the platform Worker role.

## 4. GitHub setup

### 4.1 Environments and variables

| Environment | Protection | Variables |
| --- | --- | --- |
| `workload-plan` | Required reviewers; deployment branches: default branch only | `AWS_REGION`, `TF_PLAN_ROLE_ARN`, `TF_STATE_BUCKET`, `TF_STATE_KEY`, `TF_LOCK_TABLE`, `SANDBOX_BUCKET_NAME`, `OWNER_TAG` |
| `workload-apply` | Required reviewers; deployment branches: default branch only | Same, with `TF_APPLY_ROLE_ARN` instead of `TF_PLAN_ROLE_ARN` |

- `TF_STATE_KEY` separates state by customer and repository, for example `state/<customer_id>/<repository_id>/sandbox.tfstate`.
- The state values, bucket name, and owner tag must be identical in both Environments.
- No Secret is needed in either Environment: the roles are assumed through OIDC.

Example with `gh` (repeat per Environment and variable):

```bash
gh api -X PUT repos/<owner>/<repository>/environments/workload-apply --input - <<'EOF'
{"reviewers":[{"type":"User","id":<reviewer user id>}],
 "deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
EOF
gh api -X POST repos/<owner>/<repository>/environments/workload-apply/deployment-branch-policies \
  -f name=main -f type=branch
gh variable set TF_APPLY_ROLE_ARN --repo <owner>/<repository> --env workload-apply --body <ARN>
```

### 4.2 Repository starter

Copy the directory [`templates/workload-terraform-repository`](https://github.com/a4527/GOVLENS-SERVICE/tree/main/templates/workload-terraform-repository) into the root of the new customer-owned repository. It is intentionally a template, not deployable customer IaC.

Before a first pull request, the customer administrator must:

1. Fill a local `backend.hcl` with the state bucket, lock table, Region, and `TF_STATE_KEY`. Keep it untracked.
2. Run `terraform init -backend-config=backend.hcl` and `terraform providers lock`, then commit the resulting `.terraform.lock.hcl`. This lock file is mandatory for reproducible plans.
3. Copy these platform-owned files without changing their security semantics:

   | Source in this repository | Destination in customer repo |
   | --- | --- |
   | `ci/terraform/terraform-plan.yml` | `.github/workflows/terraform-plan.yml` |
   | `ci/terraform/terraform-apply.yml` | `.github/workflows/terraform-apply.yml` |
   | `ci/terraform/canonical_plan_hash.py` | `ci/terraform/canonical_plan_hash.py` |

4. Keep Terraform `1.9.5`, the saved-plan-only apply, plan hash verification, and state `lineage`/`serial` verification unchanged.

The templates are explained in [the Terraform workflow guide](../ci/terraform/README.md). The platform foundation has its own bootstrap and runbook ([PLATFORM_DEPLOYMENT](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/sandbox/PLATFORM_DEPLOYMENT.md)); do not treat this Terraform workload state backend as foundation state.

### 4.3 Platform GitHub App

The platform operator registers one GitHub App for the organization ([ADR-0028](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/adr/ADR-0028-github-app-scope-and-external-id-ownership.md)). The customer installs it on this one repository only. The platform operator stores the App credential JSON in the platform account Secrets Manager:

```json
{"app_id": "<App ID>", "installation_id": "<installation ID>", "private_key": "-----BEGIN RSA PRIVATE KEY-----\n…"}
```

| App permission | Why |
| --- | --- |
| Contents: write | Read the IaC; create the remediation branch and commit |
| Pull requests: write | Open the remediation PR |
| Actions: write | Dispatch `terraform-plan`/`terraform-apply` and read their runs and artifacts |
| Workflows | **Not granted.** An App that can edit workflow files could bypass the approval boundary |

The Worker never uses the App's full permission set. Each token it mints is limited to this repository and to one use:

| Use | Token permissions |
| --- | --- |
| Assessment, IaC reads, commit checks | `contents: read` |
| Remediation pull request | `contents: write`, `pull_requests: write` |
| Running plan/apply and reading the results | `contents: read`, `actions: write` |

## 5. Verification and handover

### 5.1 Plan smoke test

Before any platform deployment, confirm that the Plan role trust, the state backend, and the read-only workload policy work:

```bash
gh workflow run terraform-plan.yml --repo <owner>/<repository> --ref main \
  -f deployment_id=smoke-<date> -f commit_sha=$(git rev-parse origin/main)
```

Approve the `workload-plan` run. Expected: `Authenticated as assumedRoleId …:GitHubActions` in the OIDC step, a successful `terraform state pull`, and a `Plan:` line. It changes nothing in AWS. A smoke run has no platform Deployment behind it and must never be approved for apply.

### 5.2 Values handed to the platform operator

The operator places the target in the platform's protected `ASSESSMENT_RUNTIME_JSON` and `DEPLOYMENT_RUNTIME_JSON` ([PLATFORM_DEPLOYMENT](https://github.com/a4527/GOVLENS-SERVICE/blob/main/docs/sandbox/PLATFORM_DEPLOYMENT.md)). The customer sends its values through the approved protected channel; the two Secrets already belong to the platform account, so only their ARNs go into the target.

| Value | Comes from | Target field |
| --- | --- | --- |
| Repository `<owner>/<repository>` and default branch | Customer | `github_repository`, `branch` |
| Workload AWS account ID | Customer | `aws_account_id` |
| `CustomerReadRoleArn` | Customer (section 3.4 output) | `aws_read_role_arn` |
| Resources to evaluate | Customer | `s3_bucket_id`, or `resources` (type and ID per resource) |
| External ID Secret ARN | Platform operator | `aws_external_id_secret_id` |
| GitHub App credential Secret ARN | Platform operator | `github_token_secret_id` |

## 6. First safe test

The starter's first resource is one private S3 bucket with public access block, bucket-owner-enforced ownership, default encryption, and a TLS-only bucket policy. It has `force_destroy = false`; Terraform will refuse to delete a non-empty bucket.

Use this sequence:

1. Open a PR containing the initialized lock file and the secure S3 baseline.
2. Customer reviewers merge it to the default branch.
3. Create a platform deployment for that merge commit; the platform dispatches the customer-installed plan workflow.
4. Check the plan and its mapped S3 bucket identity. If the plan is destructive or the state changed, stop for manual review.
5. Approve through the platform and the protected GitHub Apply Environment. The apply workflow uses only the saved plan and rechecks its hash and state.
6. Confirm the bucket through the platform's read-only resource path and retain only the approved non-sensitive execution evidence in customer storage.

Do not introduce an intentional insecure setting until this secure baseline has completed. Any later remediation demonstration belongs in a separately reviewed PR and must still use the protected plan/approval/apply path.

## 7. Handoff checklist

- [ ] Separate sandbox account and customer owner approved
- [ ] Customer-owned Terraform repository and default branch protected
- [ ] GitHub OIDC provider present; repository OIDC subject prefix read with `gh api`
- [ ] Customer-owned Plan (read-only) and Apply workload policies reviewed
- [ ] Onboarding stack deployed; change set and read role trust reviewed
- [ ] `workload-plan` and `workload-apply` require reviewers and allow only the default branch; variables set from stack outputs
- [ ] Starter copied, backend configured, and `.terraform.lock.hcl` committed
- [ ] Platform plan/apply workflows manually installed by the customer
- [ ] Plan smoke test succeeded
- [ ] External ID received from the platform operator and used as `ReadRoleExternalId`
- [ ] GitHub App installed on this repository only; App credential Secret stored by the platform operator
- [ ] Section 5.2 values handed over through the protected channel
- [ ] First secure S3 baseline PR merged

If any item is absent, stop before creating a platform Deployment or granting any additional permission.
