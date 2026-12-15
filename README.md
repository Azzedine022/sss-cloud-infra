# sss-cloud-infra

Infrastructure of **Cloud for SSS**, a small file share on AWS (region `eu-north-1`), built
with **Terraform** and **Ansible** and delivered by **three GitHub Actions pipelines**.
The application code lives in the sister repository
[`sss-cloud-app`](https://github.com/Azzedine022/sss-cloud-app).

## What gets built

```
 users ──HTTPS──> CloudFront ──(secret header)──> Application Load Balancer ──> EC2 Auto Scaling group (2-4 servers, private subnets)
                  (free *.cloudfront.net cert)     (+ WAF)                       Nginx -> APP, configured by Ansible at boot
 clients ──HTTPS + API key──> API Gateway ──> Lambda ──> S3 (files) + DynamoDB (name, description)
```

* **API**: serverless. API Gateway with API key, usage plan and throttling, Lambda, S3, DynamoDB.
  The upload button on the web page calls it straight from the browser, so the API allows exactly one
  origin (the CloudFront address) through CORS: an `OPTIONS` preflight answered by API Gateway, the
  `ALLOWED_ORIGIN` setting of the Lambda, and CORS headers on API Gateway's own error responses.
  The API key is never stored in the page: the user types it into the upload dialog.
* **APP**: IaaS. Auto Scaling group (target tracking on CPU) behind an ALB; the servers sit in
  private subnets **without internet access** (no NAT gateway) and reach S3 and DynamoDB through
  free gateway endpoints. They configure themselves at boot with an Ansible playbook from S3.
* **Edge**: CloudFront gives HTTPS without owning a domain; the ALB only accepts CloudFront
  (managed prefix list plus a secret header) and has a WAF (rate limit, AWS managed rules).
* **Operations**: CloudWatch alarms to an SNS topic (e-mail optional via `alert_email`), CloudTrail, SSM parameters that publish
  versions and names to the pipelines, S3 buckets that are private, encrypted and versioned.

## Repository layout

```
terraform/      the environment (api.tf, app.tf, edge.tf, network.tf, monitoring.tf, ...)
ansible/        playbook and roles base, app, nginx (run on every server at first boot)
bootstrap/      one-time setup: state bucket, GitHub OIDC roles, budget (own local state)
app-src/        git submodule: the application repo, pinned to a version tag
docker/         Dockerfile of the worker image used by the pipelines
scripts/        helpers used by the pipelines: version check, drift check, security audit
security/       findings that were reviewed and accepted
tests/          tests of the helper scripts
.github/        Pipeline 1, Pipeline 3, worker image build
VERSION         infra version (semantic versioning)
```

## Version link with the application repo

| | Infra repo | App repo |
| --- | --- | --- |
| Version | `VERSION` file, git tag `infra-vX.Y.Z` | `release.json`, git tag `app-vX.Y.Z` |
| Link | submodule `app-src` pinned to an `app-v...` tag | `requires_infra` = minimum infra version |

* Terraform tags every resource with `InfraVersion` and publishes `/sss/infra/version` in SSM.
* Pipeline 1 fails when the pinned app needs a newer infra than `VERSION`.
* Pipeline 2 (app repo) fails when the deployed infra is older than the app needs.
* The pinned app version is only used to **start** an environment. After that, the app repo
  owns the code (`current.json`, the Lambda code): infra changes never roll the app back
  (`ignore_changes` in `api.tf` and `app.tf`).

To link a new app version: `cd app-src && git fetch --tags && git checkout app-vX.Y.Z`, then commit the
changed submodule pointer in this repo, bump `VERSION` if the infra changed.

## The pipelines

### Pipeline 1, infrastructure (`pipeline-1-infra.yml`)

| Trigger | Jobs |
| --- | --- |
| Pull request | **validate**: `terraform fmt`, `validate`, ansible-lint, checkov security scan, script tests, version link |
| Push to `main` or manual run | validate, **plan** (saved plan, shown in the run summary), **apply** the same plan |
| Tag `infra-vX.Y.Z` | validate, tag must equal `VERSION`, then a GitHub release |

Safety: the apply job uses the `production` environment (optional required reviewer) and applies
**exactly the saved plan** the reviewer saw, and AWS access is OIDC only (role `sss-gha-infra`,
trusted from `main` and `production` only). After the apply, smoke tests call the APP and the API.
A rolling Auto Scaling instance refresh replaces the servers when the Ansible playbook or the
launch template changed.

### Pipeline 3, drift and security report (`pipeline-3-drift-security.yml`)

Every Monday 05:17 UTC and on demand, with the **read-only** role `sss-gha-drift`:

1. **Drift**: `terraform plan -detailed-exitcode`, lists resources that differ from the code.
2. **Security audit** of the live account (`scripts/security_report.py`): S3 hardening, open
   security groups, IMDSv2 and disk encryption, root user MFA, CloudTrail, DynamoDB backups,
   public Lambda, CloudFront HTTPS, WAF, a receiver for the alarms. Month-to-date cost is added.
3. **Code scan**: checkov on the Terraform (`.checkov.yaml`, every accepted check has a reason).

The report goes to the run summary, an artifact (90 days) and the SNS topic `sss-alerts` (mailed to you when `alert_email` is set).
The run turns red on drift or a failed check. Risks you accepted on purpose are listed in
`security/accepted-findings.txt`; they show as ACCEPTED and do not fail the run.

### Worker image (`docker/Dockerfile`, `worker-image.yml`)

Pipelines 1 and 3 run inside `ghcr.io/azzedine022/sss-worker`: Terraform (checksum verified),
AWS CLI v2, Ansible and ansible-lint, checkov, boto3. Everything is pinned, so a run today and
a run in three months use the same tools, and you can use the same image on your laptop:

```bash
docker run --rm -it -v "$PWD:/work" -w /work ghcr.io/azzedine022/sss-worker:1.0.0 bash
```

(The app pipeline needs only Python and the AWS CLI, so it uses the plain GitHub runner.)

## Secrets and security

| Topic | How it is handled |
| --- | --- |
| AWS credentials | None stored. GitHub OIDC gives short-lived credentials to three roles with different rights (admin only for apply, least privilege for the app, read-only for the report). |
| Terraform state | Private, versioned, encrypted S3 bucket, TLS only, native locking. |
| API key | Created by Terraform, only in the state. Show it with `terraform output -raw api_key`. |
| Origin secret | `random_password`, sent from CloudFront to the ALB, never in code. |
| GitHub secret | One only: `REPO_READ_TOKEN`, a fine-grained read-only token so the pipelines can read the private submodule (see below). |
| Servers | No SSH, no key pair, IMDSv2 only, encrypted disks, security updates at boot. |
| Plan artifact | May contain sensitive values, so it is deleted after 1 day. |

### Why one token is needed, and why a fine-grained one

The automatic `GITHUB_TOKEN` of a workflow only reaches the repository the workflow runs in.
Pipeline 1 and 3 also need `sss-cloud-app` (the `app-src` submodule), which is private, so they
need a token that can read it.

| | Classic personal access token | Fine-grained personal access token |
| --- | --- | --- |
| Which repositories | All repositories of the account (scope `repo`) | Only the ones you pick (here: the two SSS repos) |
| Rights | Broad: read **and write** code, issues, hooks | One permission, here Contents: read-only |
| Expiry | Can be set to never expire | Always expires (maximum one year) |
| If it leaks | Attacker can read and change everything you own | Attacker can read two repositories |

So it is a least-privilege decision, the same idea as the three AWS roles. A fine-grained token cannot
push or change anything, and it stops working on its own. Treat it like a password anyway: store
it only as an Actions secret, never in a file, an issue or a chat, and regenerate it if it was
ever shown anywhere.

## First-time setup (in this order)

1. **AWS**: bootstrap and main Terraform are applied (see `bootstrap/README.md`).
2. **GitHub, infra repo**, *Settings > Secrets and variables > Actions*:

   | Variables | Value |
   | --- | --- |
   | `AWS_REGION` | `eu-north-1` |
   | `AWS_ROLE_INFRA_ARN` | `arn:aws:iam::113415263173:role/sss-gha-infra` |
   | `AWS_ROLE_DRIFT_ARN` | `arn:aws:iam::113415263173:role/sss-gha-drift` |
   | `TF_STATE_BUCKET` | `sss-tfstate-113415263173-eu-north-1` |
   
   Secret `REPO_READ_TOKEN`: *Settings > Developer settings > Personal access tokens > Fine-grained*,
   repository access to `sss-cloud-infra` and `sss-cloud-app`, permission **Contents: read-only**.
3. **Environment**: *Settings > Environments > New environment* `production`, add yourself as required reviewer.
4. **Worker image**: *Actions > Worker image > Run workflow*. Afterwards *Your profile > Packages >
   sss-worker > Package settings > Change visibility > Public* (it contains only open-source tools).
5. **Run Pipeline 1** from the *Actions* tab. The first plan may show two small S3 object updates
   (the zip packages are rebuilt byte for byte on the runner); apply them once.

## Everyday use

```bash
# change infra:   branch -> pull request (validate) -> merge to main -> plan -> approve -> apply
# release infra:  edit VERSION, merge, then
git tag infra-v1.1.0 && git push origin infra-v1.1.0
```

Run Terraform by hand (for example from AWS CloudShell) only for the first deploy or an emergency:

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # optional: alert_email for alarm e-mails
terraform init -backend-config=backend.hcl
terraform apply
terraform output app_url
terraform output -raw api_key
```

## Cost and clean-up

Running costs are roughly 50 to 60 USD per month (my estimate: load balancer, two t3.micro, WAF; API and storage
are small). The budget in the bootstrap e-mails you at 50, 80 and 100 % and Pipeline 3 reports
month-to-date cost. To stop paying: `terraform destroy` in `terraform/` (all buckets are emptied
automatically). The bootstrap (state bucket, roles) stays and costs almost nothing; the state
bucket is protected by `prevent_destroy` until you close the project for good.
After a destroy and a new apply the app starts from the pinned `app-src` version again,
run Pipeline 2 to bring it up to date.

## Hand-in (classroom50)

The grading repository is an extra git remote of this repository:

```bash
git remote add classroom <url-of-your-classroom50-repository>
git push classroom main --tags
```

Because `app-src` is a submodule of a private repository, give the teacher read access to
`sss-cloud-app` (Settings > Collaborators) or push the app repository to its own classroom repository.
